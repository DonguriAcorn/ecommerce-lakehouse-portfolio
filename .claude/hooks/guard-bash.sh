#!/usr/bin/env bash
# Claude が打つ Bash を実行の前に見張る(PreToolUse の hook)。
# 危ない形なら終了コード 2 で止め、理由を stderr に出す(stderr は Claude に届く)。
# settings.json の deny は文字列の照合だけなので、言い方を変えた形をここで止める。
# 同じ内容を ~/.claude/hooks/ と、公開の見本として ecommerce-lakehouse-portfolio/.claude/hooks/ に置く。
# 変えたら、止める例と通す例をファイルに書き、1行ずつ流して終了コードを確かめ、もう一方にもコピーする。
# 限界: 文字列の照合なので、/usr/bin/env や変数の展開など、言い換えをすべては止められない。
#       止められたら回避せず、ユーザーに打ってもらう(CLAUDE.md の約束)ことが前提。
set -uo pipefail

# どちらの hook が止めたかを、置き場所で示す
case "$0" in "$HOME/.claude/"*) where="共通" ;; *) where="プロジェクト" ;; esac

# 2 以外の終了コード(スクリプトの誤りなど)では Claude Code は止めないので、0 と 2 以外は 2 にする
trap 'rc=$?; if [ "$rc" -ne 0 ] && [ "$rc" -ne 2 ]; then echo "guard-bash($where): hook の中でエラー(終了コード $rc)が起きたので止めました。" >&2; exit 2; fi' EXIT

block() {
  echo "guard-bash($where): 止めました($1)。ファイルを書き換えたいだけなら、python や sed ではなく Edit / Write ツールを使ってください。コマンドが必要なら、回避せず、ユーザーにターミナルで打ってもらってください。" >&2
  exit 2
}

# jq がないと照合できないので止める(全プロジェクトの Bash が止まるため、直し方を伝える)
command -v jq >/dev/null || block "jq がないため確かめられない。ユーザーに brew install jq を頼む"

# 入力の JSON から、コマンドの文字列を取り出す
raw=$(jq -r '.tool_input.command // empty') || block "入力の JSON を読めない"
# 行末の \ と改行(1つのコマンドの折り返し)はつなぎ、残りの改行はコマンドの区切りなので ; にする。タブは空白に
one=$(awk 'BEGIN{ORS=""} {if (sub(/\\$/, "")) print $0 " "; else print $0 " ; "}' <<<"$raw" | tr '\t' ' ')
# cmd: 引用符の記号だけを消した形(".env" や '.' のように囲んでも照合できる)。秘密の名前の照合に使う
cmd=$(tr -d "\"'" <<<"$one" | tr -s ' ')
# bare: メッセージ(git の -m / --message、gh の --title / --body のあとの引用符の中)を消してから、
#       引用符の記号を消した形。コマンドの照合に使う(メッセージの中の「git add .」などで止めないため)
#       -m "$(cat <<'EOF' ... EOF)" の形は、本文に " があっても消せるよう、先に heredoc の本文ごと消す
#       (この形のときだけ。bash <<EOF などの本文は消さない)
msg='(-m|--message|--title|--body)'
bare=$(perl -0777 -pe 's/(-m|--message|--title|--body)([ =]*"\$\(cat <<-?[\x27"]?(\w+)[\x27"]?)\n.*?\n[ \t]*\3[ \t]*\n/$1$2\n/gs' <<<"$raw" \
  | awk 'BEGIN{ORS=""} {if (sub(/\\$/, "")) print $0 " "; else print $0 " ; "}' | tr '\t' ' ' \
  | sed -E "s/${msg}[ =]*\"[^\"]*\"//g; s/${msg}[ =]*'[^']*'//g" | tr -d "\"'" | tr -s ' ')

# 照合(パイプを使わない。長い入力で grep が先に閉じ、pipefail で「当たらない」と誤るのを防ぐ)
has() { grep -Eq -- "$1" <<<"$cmd"; }
opt() { grep -Eq -- "$1" <<<"$bare"; }
# ; & | をまたがない、1つのコマンドの中の文字
s='[^;&|]*'
# 名前の終わり(空白、区切り記号、括弧、リダイレクト、行末)
e='([ ;&|()<>/]|$)'

# --- git: まとめての追加 ---
opt "git ${s}add${s} (-[a-zA-Z]*[fAu]|--force|--all|--update|\.|\./|:/|\*)( |;|$)" \
  && block "git add のまとめての追加か、.gitignore を無視する追加"
# --- git: コミット ---
opt "git ${s}commit${s} (-[a-zA-Z]*a[a-zA-Z]*|--all)( |;|$)" \
  && block "git commit -a(ステージしていない変更までコミットする)"
# pre-commit(gitleaks)を飛ばす形。commit の -n は --no-verify と同じ
opt "git ${s}(commit|push|merge|rebase)${s} --no-verify( |;|$)" \
  && block "--no-verify(コミット前の gitleaks を飛ばす)"
opt "git ${s}commit${s} -[a-zA-Z]*n[a-zA-Z]*( |;|$)" \
  && block "git commit -n(コミット前の gitleaks を飛ばす)"
opt "git ${s}-c core\.hooksPath" && block "core.hooksPath の書き換え(gitleaks を飛ばす)"
opt "(^|[ ;&|])SKIP=" && block "SKIP=(pre-commit の検査を飛ばす)"
# --- git: 強制 push(+ を付けた ref も強制と同じ) ---
opt "git ${s}push${s} (-[a-zA-Z]*f[a-zA-Z]*|--force[a-z-]*)( |;|$|=)" \
  && block "git push の強制(公開の履歴を書き換える)"
opt "git ${s}push${s} ([^ ;&|]*:)?\+[^ ]" && block "git push の +ref(強制 push と同じ)"
# --- git: 作業中の変更を消す ---
opt "git ${s}reset${s} --hard( |;|$)" && block "git reset --hard(コミットしていない変更が消える)"
opt "git ${s}clean ${s}-[a-zA-Z]*f" && ! opt "git ${s}clean ${s}-[a-zA-Z]*n" \
  && block "git clean -f(追跡していないファイルが消える)"
if opt "git ${s}(checkout|restore)${s} (\.|\./|:/|\*)( |;|$)"; then
  # restore --staged だけ(作業中のファイルは消えない)は通す。--worktree / -W が付けば止める
  if ! opt "git ${s}restore ${s}(--staged|-S)( |;)" || opt "git ${s}restore ${s}(--worktree|-[a-zA-Z]*W)"; then
    block "git checkout / restore で、作業中の変更をまとめて消す"
  fi
fi

# --- ホームかルートを丸ごと消す rm(rm -rf ~/作業用のフォルダ などは通す) ---
opt "rm ${s}-[a-zA-Z]*[rR][a-zA-Z]*${s} (/|~|\\\$HOME|\\\$\{HOME\})/?\*?( |;|$)" \
  && block "ホームかルートを丸ごと消す rm"

# --- terraform: AWS か状態を変える、状態の中身を出す ---
opt "terraform ${s}(apply|destroy|import|force-unlock|console)( |;|$)" \
  && block "terraform で AWS か状態を変えるコマンド(ユーザーが打つ)"
opt "terraform ${s}(show|output|state)( |;|$)" \
  && block "terraform の状態の中身を出すか、変えるコマンド"

# --- aws: 消す操作と、認証情報を出す操作 ---
opt "aws ${s}s3 (rm|rb|mv)( |;|$)" && block "S3 のオブジェクトかバケットを消す"
opt "aws ${s}s3 ${s}--delete" && block "S3 の sync --delete(先のファイルを消す)"
opt "aws ${s} delete-[a-z-]+" && block "AWS のリソースを消す(delete-*)"
opt "aws ${s}configure (get|export-credentials)( |;|$)" && block "AWS の認証情報を出す"
if has "aws ${s}athena ${s}start-query-execution"; then
  grep -Eiq 'drop |delete from|truncate ' <<<"$cmd" \
    && block "Athena で DROP / DELETE(Iceberg ではデータも消える)"
fi

# --- 環境変数をまとめて出す(鍵やトークンが入っていることがある) ---
opt "(^|[;&|] *)(printenv|env|export -p|set)( *$| *[;&|])" && block "環境変数をまとめて出す"

# --- 秘密のファイル(どのコマンドからでも、名前を出したら止める) ---
# 見本のファイル(.env.example など)は通すため、先に消してから調べる
sec=$(sed -E 's/\.(env|tfvars)\.(example|sample|template)//g' <<<"$cmd")
grep -Eq -- "(^|[ /=(<>])\.env(\.[A-Za-z0-9_-]+)?${e}|~/\.aws|\.aws/|~/\.ssh|\.ssh/|credentials[^ ]*\.csv|\.pem${e}|\.p8${e}|\.tfvars|\.tfstate|secrets\.toml|\.git-credentials|\.netrc|\.config/gcloud|\.dbt/profiles\.yml" <<<"$sec" \
  && block "秘密のファイルかフォルダの名前を含む"

exit 0
