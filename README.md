# ecommerce-lakehouse-portfolio

[![pr-check](https://github.com/DonguriAcorn/ecommerce-lakehouse-portfolio/actions/workflows/pr-check.yml/badge.svg)](https://github.com/DonguriAcorn/ecommerce-lakehouse-portfolio/actions/workflows/pr-check.yml)
[![deploy-prod](https://github.com/DonguriAcorn/ecommerce-lakehouse-portfolio/actions/workflows/deploy-prod.yml/badge.svg)](https://github.com/DonguriAcorn/ecommerce-lakehouse-portfolio/actions/workflows/deploy-prod.yml)

ブラジルの EC モール Olist の公開データ(7表、約 10 万注文)を、業務システムから毎日届くファイルとして取り込み、AWS 上で整形・集計して、ダッシュボードで公開するまでのデータ基盤です。
S3 + Iceberg、dbt(Athena)、Airflow、Terraform、GitHub Actions を使い、取り込みの検証と隔離、流し直しても結果が変わらない処理、dev と prod の2環境、承認つきの本番デプロイまでを作り、数字で確かめました。

- 公開アプリ: https://ecommerce-lakehouse-portfolio-woun4frc84qvxofobwl2ik.streamlit.app/

![ダッシュボードの画面(売上 KPI)](docs/images/dashboard.png)

## 開発の背景

EC の会社では、注文や商品のデータが業務システムから毎日届き、それを売上やリピート率の数字にして、いろいろな部署が見ます。その途中では、データが遅れて届く、決まりから外れた値が混ざる、同じ日を流し直す、部署ごとに数字の定義がずれる、といったことが起きます。

分析の仕事では、できあがった表を使う側でした。データが届いてから数字になるまでの間で、こうした問題をどう扱うかを、作る側として一通り確かめるために作りました。

## 想定するユーザー

Olist の社内で、売上と顧客の動きを見る人を想定しています(公開版は、ライセンスに合わせて集計だけを載せています)。

| ユーザー | 見る画面 | 知りたいこと |
| --- | --- | --- |
| 経営・営業企画 | 売上 KPI、期間比較 | 売上と注文数の推移。前の期間と比べて、どれだけ増えたか |
| マーケティング | リピート率 | 2回目の購入につながっているか(年と州ごと) |
| カテゴリの担当 | カテゴリランキング | どのカテゴリが売れているか。レビューの評価はどうか |

## 全体図

![全体図: データソース → 取り込み(Raw)→ Bronze → Silver → Gold → 公開](docs/images/architecture-dataflow.svg)

図の元のファイルは [docs/images/architecture-dataflow.drawio](docs/images/architecture-dataflow.drawio)(draw.io で編集できます)。

- Airflow は手元の Docker で動かし、AWS へは1時間で切れる一時キーで入ります。無人で毎日動かしているのではなく、手元から流しています(本番の全期間も、期間を区切った流し直しで入れました)。
- 公開アプリは AWS に接続せず、リポジトリに置いた集計(Parquet)を DuckDB で読みます。

## 使ったデータ

| 項目 | 内容 |
| --- | --- |
| 出典 | [Olist の公開データ](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)(Kaggle、ブラジルの EC モール) |
| 期間 | 2016-09-04〜2018-10-18 の 775 日(レビューだけ 2018-10-29 まで) |
| 規模 | 約 10 万注文。9表のうち7表を使う |
| 届き方 | 過去の CSV を、業務システムが毎日ファイルを送ってくる形(届いた日ごとの JSON Lines)に作り直し、1日ずつ流す([7表のリプレイ](docs/design/replay-tables.md)) |

| 表 | 中身 | 1行の単位 | 行数 | 届き方 |
| --- | --- | --- | ---: | --- |
| orders | 注文 | 注文の出来事(購入、承認、発送、配達など) | 99,441 注文 | 出来事が起きた日に届く |
| order_items | 注文の明細 | 注文 × 商品 | 112,650 | 購入日に、毎日届く |
| reviews | 購入後のレビュー | レビュー × 注文 | 99,224 | 客が答えた日に、毎日届く |
| customers | 顧客 | 注文ごとの顧客 | 99,441 | 初日に全件 |
| sellers | 出品者 | 出品者 | 3,095 | 初日に全件 |
| products | 商品 | 商品 | 32,951 | 初日に全件 |
| product_category_name_translation | カテゴリ名の英訳 | カテゴリ | 71 | 初日に全件 |

- 売上は、明細の「価格 + 送料」で数えます。そのため、決済(payments)と位置情報(geolocation)の2表は使っていません([ADR 0011](docs/adr/0011-replay-tables-from-bi.md))。

## データの層

| 層 | 置き場所 | 持つもの | 作り方 |
| --- | --- | --- | --- |
| Raw | S3 の raw/(Parquet) | 届いたファイルを、検証して型を付けたもの。届いた日ごとに積む | Python([ingestion/](ingestion/)) |
| Bronze | Glue の外部テーブル | Raw をそのまま SQL で読める形にしたもの | Terraform |
| Silver | Iceberg | 表ごとの「いまの状態」。orders は出来事を注文ごとに畳み、ほかの6表はキーごとに最後に届いた1行を残す。表どうしは結合しない | dbt(incremental + MERGE) |
| Gold | Iceberg | 画面から逆算したスター型。毎回作り直す | dbt(table) |
| 公開用の集計 | リポジトリの [app/data/](app/data/)(Parquet) | Gold を月 × 州、月 × カテゴリなどに集計した4表。行単位のデータは含まない | dbt + export のスクリプト |

Gold は、明細と注文の2つの事実テーブルと、3つのディメンションです([設計書](docs/design/gold-design.md)、[ADR 0015](docs/adr/0015-gold-grain-and-scd2.md))。

```mermaid
erDiagram
    dim_customer ||--o{ fact_orders : customer_sk
    dim_customer ||--o{ fact_order_items : customer_sk
    dim_date ||--o{ fact_orders : purchase_date
    dim_date ||--o{ fact_order_items : purchase_date
    dim_product ||--o{ fact_order_items : product_id
    fact_orders ||--o{ fact_order_items : order_id
```

- fact_order_items(明細1行)は売上とランキングに、fact_orders(注文1件)は注文数とリピート率に使います。
- dim_customer は SCD2 です。dbt の snapshot は使わず、購入日時の順に並べて、州と郵便番号が変わった所で期間を区切ります(過去の注文を、その時点の州で数えるため)。
- 指標(売上、注文数、リピート率など)は [semantic/metrics.yml](semantic/metrics.yml) の1か所で定義し、画面はこの定義を通してだけ数字を出します。重複を除いた人数は、月を足して年にしない(年は別の表で数える)ようにしています。

## データ品質

問題の種類ごとに、止めるか、悪い行だけを外すかを決めました([エラーの設計](docs/design/error-handling.md)、[ADR 0019](docs/adr/0019-validate-and-type-before-bronze.md))。

| 見つけたもの | 扱い |
| --- | --- |
| その日のファイルがない、読めない、必要な列が欠けている | 取り込みを止める。止めた日より前の日は残るので、同じ期間を流し直せばよい |
| キーが空、日時として読めない、決まった値以外、同じファイル内の重複 | その行だけを quarantine/ に移し、残りの行は通す。理由は JSON Lines のログに残す |
| 隔離した行が、その日の 1% を超える | 元データ側の大きな異常とみなし、取り込みを止める |
| 日をまたいだ重複、一意性、NULL、参照の整合 | dbt のテスト(113 個) |
| 公開用の集計の売上が Gold の合計と合わない | dbt のテストで失敗にする(1セント未満は丸めの誤差として許す) |
| 毎日届く3表の鮮度 | dbt のテスト(日々の運用だけ。過去の期間の流し直しでは外す) |

確かめた結果:

- 同じ期間を流し直しても、Silver は MERGE なので結果が変わりません。Silver 7表のキーの種類の数が、元の CSV と一致することを確かめました。
- 本番に全期間を入れたあと、dev との差分が 0 であることを確かめました。
- Python のテストは pytest で 82 本です。

## 運用

- 流し直し: 手動の DAG で、期間の窓ごとに 取り込み → S3 → dbt run → dbt test を1回ずつ流します。実測は 30 日の窓で 1 分 40 秒、120 日の窓で 2 分 21 秒(時間の大半は dbt)。一時キーの期限(1時間)に収まるよう、窓を分けて、窓の前にキーを発行し直します([ADR 0014](docs/adr/0014-backfill-by-window.md))。
- Iceberg の整理: 手動の DAG で、Silver の7表を OPTIMIZE(小さなファイルをまとめる)→ VACUUM(古いスナップショットを消す)します。orders の Silver では、S3 上の Parquet が 109 個から 25 個に減り、行数と中身が変わらないことを確かめました([ADR 0013](docs/adr/0013-iceberg-maintenance.md)、[手順と結果](docs/design/iceberg-maintenance.md))。
- 失敗したとき: リトライは2回・5分おき(dbt test だけは 0)。dbt の失敗は、結果のファイルから失敗した部分だけを要約して、タスクのログに出します。取り込みのログは S3 の logs/ に上げ、Airflow と dbt のログは手元に 90 日残します。

## CI/CD

```mermaid
flowchart LR
    PR[Pull Request] --> CHK["PR のチェック6つ<br/>ruff / pytest<br/>terraform plan × 3<br/>dbt build(練習用の場所)"]
    CHK --> MERGE[main へマージ]
    MERGE --> PLAN[prod の plan を保存]
    PLAN --> APPROVE{人が承認}
    APPROVE --> APPLY[保存した plan だけを apply]
```

- main には PR からしか入れず、6つのチェックが通らないとマージできません。変えた場所に関係のないチェックは飛ばします。
- dbt のチェックは、dev の Bronze の3日分を読み、PR 専用の練習用のスキーマに作ります(同時に流れる PR は1つだけ)。
- 本番は、plan の内容を見て人が承認してから、保存した plan だけを apply します。変更がなければ apply は飛びます。
- CI/CD が扱うのはインフラ(Terraform)です。本番のデータの更新は、手元の Airflow から流します。

## セキュリティと権限

- GitHub Actions は OIDC でロールを借り、長期の鍵を持ちません。ロールは、読むだけの plan 用、PR の dbt 用(練習用の場所にだけ書ける)、本番の apply 用の3つで、書き込みのロールは PR からは借りられません([ADR 0017](docs/adr/0017-github-actions-oidc-roles.md))。
- 本番の apply 用のロールには権限境界をかけ、境界つきのロールしか作れず、境界と自分自身は変えられないようにしました。データの読み書きもできません。
- 取り込みのロールは S3 の raw/ だけを読み書きできます。Athena は1回のクエリで読める量を 1 GiB までにしています。
- 顧客の ID は、Gold で salt つきの SHA-256 にし、郵便番号は先頭3桁に丸めます。salt はリポジトリに置きません。
- 鍵やアカウント ID はファイルに書かず、コミットの前に gitleaks で確かめます。
- 詳しくは [権限の設計](docs/design/permissions.md) と [シークレットの扱い](docs/design/secrets.md)。

## 使っている技術

| 役割 | 技術 |
| --- | --- |
| 保存 | S3、Apache Iceberg、Glue Data Catalog |
| 整形・集計 | Athena、dbt(dbt-athena) |
| 取り込み | Python 3.12(pandas、pyarrow、boto3)、uv |
| 実行の管理 | Airflow 3(ローカルの Docker Compose) |
| インフラ | Terraform(環境は dev と prod。共通のモジュール) |
| CI/CD | GitHub Actions(OIDC)、ruff、pytest、gitleaks |
| アプリ | Streamlit、DuckDB、自前のセマンティックレイヤー |

## 費用

- AWS Budgets で月 10 ドルを上限の目安にし、実績が 50 / 80 / 100% に達したらメールが届くようにしています(止める仕組みではなく、気づくための通知です)。
- Athena は1回のクエリで 1 GiB までしか読めないようにして、誤った全件スキャンの費用を抑えています。
- 公開アプリは Streamlit Community Cloud(無料)で、AWS には接続しないため、閲覧による AWS の費用はかかりません。

## 実務との違い

- 公開の形(リポジトリの Parquet + DuckDB)は、無料で、AWS の鍵を持たずに公開するための工夫です。社内で運用するなら、社内のアプリから SSO と読み取り専用のロールで Athena に直接つなぎます。
- 運用は人が手元で流す前提で、障害の通知は Airflow の画面とログだけです。
- 規模に合わせて外したものと、その理由は [やらないこと](docs/scope-not-doing.md) にまとめました。

## 動かし方

公開アプリを手元で開くだけなら、AWS は要りません(リポジトリの集計を読みます)。

```bash
uv sync
uv run streamlit run app/app.py
```

パイプライン全体(AWS の構築、Airflow、dbt)を動かす手順は、[docs/onboarding.md](docs/onboarding.md) の「日々の動かし方」にあります。AWS のアカウントと、Kaggle から取った元データが必要です。

## リポジトリの構成

| フォルダ | 役割 |
| --- | --- |
| [simulator/](simulator/) | 業務システムの代わり。元の CSV から、毎日届くファイルを作る(パイプラインではない) |
| [ingestion/](ingestion/) | 取り込みの Python。検証、隔離、Raw の書き出し、S3 へのアップロード、ログ、Iceberg の整理、公開用の export |
| [dbt/](dbt/) | Silver、Gold、公開用の集計のモデルとテスト |
| [airflow/](airflow/) | Docker Compose と DAG(毎日の取り込み、流し直し、Iceberg の整理) |
| [terraform/](terraform/) | AWS の定義。共通のモジュールと、dev / prod / アカウント共通の3か所 |
| [semantic/](semantic/) | 指標の定義と、それを計算する関数 |
| [app/](app/) | Streamlit のダッシュボード(4画面)と公開用の集計 |
| [tests/](tests/) | pytest のテスト |
| [.github/workflows/](.github/workflows/) | PR のチェックと本番のデプロイ |
| [docs/](docs/) | 案内、設計書、ADR |

## AI 開発ツールの使い方

開発には Claude Code を使い、守りたい強さごとに置き場所を分けました([ADR 0009](docs/adr/0009-ai-dev-setup.md))。

| 内容 | 置き場所 | 例 |
| --- | --- | --- |
| 絶対に止めること | [.claude/settings.json](.claude/settings.json) の deny と hook | 秘密のファイルを読む、まとめての `git add`、`terraform apply` |
| いつも守ること | [CLAUDE.md](CLAUDE.md) | 1ステップずつ進める、AWS を変える前に承認を得る |
| ときどきやる手順 | [.claude/skills/](.claude/skills/) | terraform plan の読み解き、セッションの終わりの確認 |
| 大きな方針の批評 | [.claude/agents/](.claude/agents/) | スコープの変更やデータが消える恐れのある作業の前に、批評役に3回レビューさせる |

- AWS を変えるコマンド(`terraform apply` など)は、AI ではなく人が打ちます。
- deny は文字列の照合なので完全ではありません。最後の守りは、コミットの前の gitleaks です。

## 文書の案内

- 案件に入った人向けの案内: [docs/onboarding.md](docs/onboarding.md)(地図、日々の動かし方、変更から本番まで、つまずきやすい点)
- 設計の判断: [docs/adr/](docs/adr/)(19 本。多くに「あきらめたこと」を書いています)
- 設計書: [docs/design/](docs/design/)
- 要件と計画: [docs/handoff.md](docs/handoff.md)

## データの出典とライセンス

- データ出典: [Brazilian E-Commerce Public Dataset by Olist](https://www.kaggle.com/datasets/olistbr/brazilian-ecommerce)(Kaggle)。ライセンスは [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/)。
- `app/data/` の集計は元データからの派生物で、同じ CC BY-NC-SA 4.0 で公開します。行単位のデータは公開しません。
- 非商用の学習用ポートフォリオです。金額の単位はブラジルレアル(BRL)です。
- コードのライセンスは [MIT](LICENSE) です(データには適用しません)。
