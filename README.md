# ecommerce-lakehouse-portfolio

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

## 実務との違い

- 公開の形(リポジトリの Parquet + DuckDB)は、無料で、AWS の鍵を持たずに公開するための工夫です。社内で運用するなら、社内のアプリから SSO と読み取り専用のロールで Athena に直接つなぎます。
- 運用は人が手元で流す前提で、障害の通知は Airflow の画面とログだけです。費用は Budgets のアラート(月 10 ドル)と、Athena の1回 1 GiB の上限で見張っています。
- 規模に合わせて外したものと、その理由は [やらないこと](docs/scope-not-doing.md) にまとめました。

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
