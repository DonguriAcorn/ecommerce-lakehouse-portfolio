# 案件に入った人向けの案内

このリポジトリで、既存の環境(dev と prod)を使って作業を始めるための案内です。ゼロから AWS を立ち上げる手順は書きません(理由は [やらないこと](scope-not-doing.md))。全体の説明は [README](../README.md) にあります。

- 最終確認日: 2026-11-29(コマンドとファイル名を、リポジトリの実物と照らし合わせた。実行はしていない)
- 確認したコミット: 53f197a(main)
- 構成を変えたら、この文書も直す。[CLAUDE.md](../CLAUDE.md) の「リポジトリの構成」と重なるが、そちらは Claude の作業用でファイル名まで、こちらは人向けでフォルダの役割まで書く。

## 1. 最初に読むもの(順番)

1. [README](../README.md): 何を作ったか、全体図
2. [docs/adr/](adr/): 設計の判断(19 本。各 ADR の「あきらめたこと」に弱い点がある)
3. このファイル: 日々の動かし方、変更から本番まで、つまずきやすい点
4. [docs/tasks.md](tasks.md): 進み具合と、次にやること

## 2. リポジトリの地図(フォルダの役割)

| フォルダ | 役割 | 詳しく |
| --- | --- | --- |
| simulator/ | 業務システムの代わり。元の CSV から、届いた日ごとのファイルを作る(パイプラインではない) | [replay-tables.md](design/replay-tables.md) |
| ingestion/ | 取り込みの Python。検証・隔離・型付けをして Raw に書く。S3 へのアップロード、ログ、Iceberg の整理、公開用の export もここ | [error-handling.md](design/error-handling.md) |
| dbt/ | Silver と Gold と公開用の集計(`pub_`)のモデル、テスト、接続先(dev / prod / ci) | [gold-design.md](design/gold-design.md) |
| airflow/ | ローカルの Docker での実行の管理。DAG は3つ | 下の「日々の動かし方」 |
| terraform/ | AWS の定義。bootstrap(状態の置き場)、global(アカウント共通)、modules、envs/dev と envs/prod | [permissions.md](design/permissions.md) |
| semantic/ | 指標の定義(YAML)と、DuckDB で読む関数 | [metrics.yml](../semantic/metrics.yml) |
| app/ | Streamlit のダッシュボードと、公開用の Parquet(`app/data/`) | [ADR 0018](adr/0018-public-export-and-license.md) |
| tests/ | pytest のテスト | |
| .github/workflows/ | PR のチェックと、本番へのデプロイ | 下の「変更から本番まで」 |
| .claude/ | Claude Code の設定(止める操作、手順書、批評役) | [ADR 0009](adr/0009-ai-dev-setup.md) |

## 3. データの層と環境

![全体図](images/architecture-dataflow.svg)

図の元のファイルは [architecture-dataflow.drawio](images/architecture-dataflow.drawio)。フォルダや DAG を変えたら、図も直して SVG に書き出し直す。

| 層 | 置き場所 | 作るもの |
| --- | --- | --- |
| Raw | S3 の `raw/` | 検証済みの Parquet。orders は出来事を1行ずつ |
| Bronze | Glue の `ecom_<環境>_bronze` | Raw の外部テーブル(Terraform) |
| Silver | `ecom_<環境>_silver`(Iceberg) | 「いまの状態」に畳んだ7表(dbt、MERGE) |
| Gold | `ecom_<環境>_gold` | 事実2、dim 3、公開用の集計 `pub_`(dbt) |

- 環境は dev と prod の2つ。S3 のバケットは環境ごとに1つ、Athena の workgroup は `ecom-<環境>`。
- PR チェック用の `ecom_ci` が別にあり、dev の Bronze を読んで、練習用の Silver / Gold に作る。

## 4. 日々の動かし方

前提: 手元に AWS CLI のプロファイル(`ecom-dev-ingest`、`ecom-dev-transform`、`ecom-prod-ingest`、`ecom-prod-transform`)がある。バケット名とソルトは `airflow/.env` にある(Git の管理外。見本は `airflow/.env.example`)。

### 4-1. 一時キーを発行する(Airflow を使う前に、毎回)

```bash
# 4つのロールを借りて、一時キーを ~/.ecom-airflow/credentials に書き出す(期限は1時間)
bash airflow/refresh_credentials.sh
```

### 4-2. Airflow を起動し、DAG を流す

```bash
# 5つのサービス(Airflow 本体と Postgres)を起動する。画面は http://127.0.0.1:8080
docker compose -f airflow/docker-compose.yaml up -d
```

| DAG | 何をするか | 渡すもの |
| --- | --- | --- |
| `olist_daily` | 1日分: 取り込み7表 → S3 → `dbt run` → `dbt test`。取り込みの後ろで、ログを S3 へ上げる | `target_date` |
| `olist_backfill` | 期間の窓の流し直し(窓ごとに、取り込み → S3 → dbt) | `start_date`、`end_date`、`env`(dev / prod、既定 dev) |
| `iceberg_maintenance` | dev の Silver 7表の整理(OPTIMIZE → VACUUM。スナップショットは 7 日残す。[手順と結果](design/iceberg-maintenance.md)) | なし(`ecom-dev-transform` で固定) |

- どれもスケジュールなしの手動実行。一時キーが1時間で切れるため、定期実行は動かない。
- 期間が長いときは、窓を分け、窓の前に 4-1 をやり直す(120 日の窓で約 2 分半が目安。[ADR 0014](adr/0014-backfill-by-window.md))。
- 新しい DAG は一時停止で作られる。`airflow dags unpause <dag_id>` が要る。

### 4-3. dbt を手元で流す

```bash
# 環境変数を読み込む(LAKE_BUCKET と PII_SALT が必須。中身は画面に出さない)
set -a && source <(grep -E '^(LAKE_BUCKET|PII_SALT)=' airflow/.env) && set +a
# 公開用の集計(pub_)だけを、dev に作る。prod は --target prod
uv run dbt run --project-dir dbt --profiles-dir dbt --target dev --select tag:pub
```

### 4-4. 公開アプリのデータを更新する

```bash
# 公開用の4表を Athena で読み、app/data/ に Parquet と status.json を書く(公開用は --env prod)
AWS_PROFILE=ecom-prod-transform uv run python -m ingestion.export_pub --env prod
```

その後、`app/data/` の変更を PR で main に入れると、Streamlit Community Cloud が読み直す。手元で開くときは `uv run streamlit run app/app.py`。

## 5. 変更から本番まで

1. 枝を切る。main へは直接 push できない(docs だけの変更も PR が要る)。
2. PR を出すと、チェックが6つ走る: ruff、pytest、terraform plan(global / dev / prod)、dbt build(`ecom_ci`)。変えた場所に関係ないものは「スキップ」になり、必須のチェックとしては満たされる。
3. マージ後、`deploy-prod.yml` が prod の plan を保存し、GitHub の Environments `prod` で承認を待つ。承認すると、保存した plan だけを `ecom-prod-deployer` が apply する。変更がなければ apply は飛ぶ。
4. 本番の dbt とデータの流し込みは、CI ではなく、手元の Airflow(`env=prod`)から行う。
5. 手元の dev の Terraform は、`terraform plan` の中身を読んでから、ユーザー自身が `apply` する。

役割(ロール)

| ロール | 用途 |
| --- | --- |
| `portfolio-admin`(IAM ユーザー) | 人の入口。他のロールを借りる |
| `ecom-<環境>-ingest` / `-transform` | 取り込み(raw/ の読み書き)と、dbt・Athena |
| `ecom-ci-plan` / `ecom-ci-dbt` | PR の plan(読むだけ)と、`ecom_ci` への dbt |
| `ecom-prod-deployer` | 本番の apply。権限境界つきのロールしか作れない |

詳しくは [permissions.md](design/permissions.md) と [ADR 0017](adr/0017-github-actions-oidc-roles.md)。

## 6. つまずきやすい点

- 一時キーは1時間で切れる。Airflow が AWS のエラーを出したら、まず 4-1 をやり直す。
- `dbt` を動かすターミナルでは、`LAKE_BUCKET` と `PII_SALT` を `export` しておく。ないと、接続先かハッシュで失敗する。
- dbt のモデルでは、`{{ }}` の中に `--` のコメントを書かない(Jinja の構文エラーになる)。
- 過去の窓の `dbt test` では、`silver_freshness` を除く(毎日の運用用で、過去の窓では失敗するため)。`olist_backfill` は除外済み。
- Terraform が管理するものは、GUI で変えない。plan の緑は、`No changes.` を見て初めて意味がある(権限が足りないと、リソースが消えたと見なす plan が出ることがある)。
- Streamlit は `app/` の外を読み直さない。`semantic/` を変えたら、サーバーを起動し直す。
- `app/data/` は dev の版を手元で作ることがあるので、コミットするのは prod から export した版だけにする。
- `git add .` は使わない(止められる)。ファイルを指定して追加する。`uv run pre-commit install` は、マシンごとに1回。
- 秘密の値(アカウント ID、鍵、ソルト)はファイルに書かない。置き場所は [secrets.md](design/secrets.md)。

## 7. 決まりごと

設計の判断は [docs/adr/](adr/)、要件と計画は [handoff.md](handoff.md)、進み具合は [tasks.md](tasks.md)。新しい判断をしたら、ADR か docs/design に残す。
