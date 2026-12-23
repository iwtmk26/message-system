# Teams 通知の Webhook 化（メンション付き）設計メモ

| 項目 | 内容 |
|---|---|
| 作成日 | 2026-12-15 |
| 状態 | **本番・テスト環境ともに反映済み**（担当者の報告、2026-12-23）。改修はブランチ `claude/project-thread-6lpy4k`（`main` にマージ済み）。下の「反映の状況」を参照 |
| 方式 | 共有フォルダの資料「Teams連携の方法.pptx」の AWS 実装パターン1（Lambda から Teams Workflows の Webhook へ直接 POST） |

## 0. 反映の状況（2026-12-23 時点）

| 項目 | 状況 |
|---|---|
| テスト環境への反映 | 反映済み（担当者の報告） |
| 本番環境への反映 | 反映済み（担当者の報告）。手順は 6章 |
| 本番の `NOTIFY_MODE` が今 `webhook` か | **確認が必要**。`email` または未設定なら、反映済みでもメール方式で動く（3.1） |
| メンションの通知が実際に届いたこと（本番） | **確認が必要**。本番で伝言を1件登録し、「71_伝言メモ」のカードと伝言先へのメンションの通知を確かめる（6.0 の 6） |

確かめ方（見るだけで、設定は変えない）:

- `NOTIFY_MODE`: AWS コンソール → Lambda `message-api-tf` →「設定」→「環境変数」で値を見る。
- 届いたか: Lambda のログ（`/aws/lambda/message-api-tf`）の `teamsWebhook status=` の行と、Teams の通知を見る。`202` は「受け付けた」だけで、投稿の成功ではない（3.1）。

## 1. 目的

今の通知は、Lambda が SES（AWS のメール送信サービス）でメールを送り、Teams チャネルのメールアドレスに届ける方式。この方式では、宛先の社員にメンション（@ で名指しし、本人に通知が飛ぶ機能）を付けられない。

Teams の Workflows（Power Automate のワークフロー）の Webhook（決まった URL へ HTTP で送ると、Teams に投稿してくれる受け口）へ、Adaptive Card（Teams のカード形式の JSON）を送る方式に切り替え、伝言先の社員にメンションを付ける。

## 2. 今の作りで確認したこと（2026-12-15、コードで確認）

| 項目 | 内容 |
|---|---|
| 社員情報の保管先 | DynamoDB の `Members` 表（RDS ではない）。項目は `memberId`・`memberName`・`displayName`（任意）・`fromEmail`（任意） |
| UPN | **項目なし**。追加が必要 |
| 社員の管理画面 | 「社員の管理」画面（`feature/register-phone-check` で追加）は、退職者の表示・非表示の切り替えだけ。名前などの項目の追加・編集は、AWS コンソールの DynamoDB で直接行う（`docs/運用手順.md` 1章） |
| 伝言先の持ち方 | 伝言の `destination` に `Members.memberName` の文字列がそのまま入る |
| Lambda の通信 | VPC（AWS 内の閉じたネットワーク）の外。インターネットへ直接出られる（担当者が確認済み）。NAT・VPC エンドポイントは不要 |
| Lambda の実行ロール | `message-api-role-g1obgy4b`。Terraform の管理外（読み込むだけ）。本番とテストで共用 |

## 3. 変更の内容

### 3.1 API（`backend/message-api/`）

- `TeamsNotifier.java`（新規）: Adaptive Card の JSON を作り、Webhook へ POST する。
- `Handler.java`: 伝言の保存の後、`sendEmail` の代わりに `notifyTeams` を呼ぶ。
- `pom.xml`: Secrets Manager（AWS のパスワード保管庫）を読む部品を追加。

通知方式は、Lambda の環境変数 `NOTIFY_MODE` で切り替える。

| `NOTIFY_MODE` | 動き |
|---|---|
| `email`（未設定のときも） | 今までどおり SES でメール |
| `webhook` | Webhook へカードを送る。**失敗したら、`TEAMS_EMAIL` があればメールで送り直す** |

`webhook` のときの細かい決まり:

- Webhook の URL は、環境変数 `TEAMS_WEBHOOK_SECRET_ID` が指すシークレットから読む。URL はコード・環境変数・ログに置かない。ログには状態コードとメンションの有無だけを出す。
- 伝言先の社員の `Members.upn` が UPN の形（`xxx@yyy.zz`）なら、メンションを付ける。ない・形が違うときは、メンションなし（名前だけ）で送る。形が違う値を送ると投稿自体が失敗するため、送る前に確かめる。
- メンションは、本文の `<at>伝言先の名前</at>` と `msteams.entities` の `text` を一字一句そろえ、`mentioned.id` に UPN を入れる。名前には `memberName` を使う。
- 利用者が入力した文字に `<at>` があれば取り除く（意図しないメンションを防ぐ）。
- 送信の失敗（例外・2xx 以外）では、伝言の登録を止めない（API は `SUCCESS` を返す）。
- 応答の 202 は「受け付けた」だけで、Teams への投稿の成功ではない。Teams 側の失敗は、Lambda では分からない（ワークフローの実行履歴で確認する）。
- タイムアウト: 接続 5 秒、応答 10 秒。

送るカードの中身:

```
【電話伝言】社員A 宛
@社員A さんへ伝言があります。     ← UPN があるときだけ
伝言先  社員A
受電者  社員B
──────────
（伝言の本文。1行目は【電話先】会社名）
```

### 3.2 社員情報（`Members`）

- 項目 `upn`（任意、文字列）を追加する。表の作り直しは不要（DynamoDB は項目を自由に足せる）。
- 登録は、今までどおり AWS コンソールで行う（5.4・6章の手順）。「社員の管理」画面で `upn` を入れられるようにするかは、別に決める（8章）。
- `GET /members` の応答には `upn` を含めない（画面では使わないため）。

### 3.3 Terraform

| 場所 | 追加するもの |
|---|---|
| `terraform/`（本番） | シークレット `message-api/teams-webhook-url`、環境変数 `NOTIFY_MODE`（変数 `notify_mode`、**既定は `email`**）・`TEAMS_WEBHOOK_SECRET_ID` |
| `terraform-test/` | シークレット `message-api-test/teams-webhook-url`、環境変数 `NOTIFY_MODE = "webhook"`・`TEAMS_WEBHOOK_SECRET_ID` |

- シークレットの「値」（URL）は Terraform に書かない。書くと state（Terraform の記録ファイル）に残るため。担当者がコンソールか CLI で入れる。
- 実行ロール `message-api-role-g1obgy4b` は Terraform の管理外で、本番とテストで共用。担当者の AWS ユーザーには、ロールの権限を変える権限（`iam:PutRolePolicy`）がなく、Terraform で付けようとすると 403 になった（2026-12-15）。そのため、権限は Terraform では付けず、AWS の管理者に頼む（5.0）。

## 4. 確認したこと

| 内容 | 方法 | 結果 |
|---|---|---|
| カードの JSON（メンションあり／UPN なし・形が違う／`<at>` の除去／改行・引用符） | 単体（JUnit、`TeamsNotifierTest`） | OK（12-15） |
| 手元の仮サーバーへの送信（202 で成功、500 で失敗、つながらないときも例外にならない） | 単体 | OK（12-15） |
| `mvn test`（全体） | 単体 | OK（12-15） |
| `terraform validate`（本番・テスト） | 文法 | OK（12-15） |
| 実際の Teams への投稿、メンションの通知 | テスト環境 | OK（12-15、担当者が目視。ロールへの権限（5.0）を管理者に追加してもらった後） |
| Workflows がメンションの書き方を受け付けるか | テスト環境 | **未確認**。Microsoft の資料は「Incoming Webhook」向けの記載で、Workflows での動きは試して確かめる |

`npm run dev`（仮データ）は API を使わないため、この改修の確認には使えない。

## 5. 担当者の作業（テスト環境で確かめる）

### 5.0 実行ロールの権限（AWS の管理者に頼む）

Lambda がシークレットを読むには、実行ロール `message-api-role-g1obgy4b` に次の権限が要る。ロールの権限を変えられる人（AWS の管理者）に、コンソールの IAM →「ロール」→ 上記のロール →「許可を追加」→「インラインポリシーを作成」→ JSON で、次を追加してもらう。ポリシー名の例は `message-api-read-teams-webhook`。本番用のシークレットも含めた形なので、1回の依頼で済む。

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Action": "secretsmanager:GetSecretValue",
    "Resource": [
      "arn:aws:secretsmanager:ap-northeast-1:<アカウントID>:secret:message-api-test/teams-webhook-url-*",
      "arn:aws:secretsmanager:ap-northeast-1:<アカウントID>:secret:message-api/teams-webhook-url-*"
    ]
  }]
}
```

`<アカウントID>` は、依頼する人が自分の AWS アカウントの12桁の数字に置き換える。権限がないと、Webhook は使われず、メールで送り直される（ログに `teamsWebhook setup failed` と `fallback to email` が出る）。

### 5.1 Teams で Webhook を作る（「99_テスト」用）

1. Teams で「99_テスト - 20_技術部」チャネルを開く。
2. チャネル名の右の「…」→「ワークフロー」を選ぶ。
3. 「Webhook 要求を受信するとチャネルに投稿する」（英語表示では「Post to a channel when a webhook request is received」）を選ぶ。
4. ワークフローの名前（例: `伝言メモ通知（テスト）`）を入れ、「次へ」。
5. チーム・チャネルが「99_テスト」になっていることを確かめ、「ワークフローを追加」。
6. 表示された URL を「コピー」する。**この URL を知っていれば誰でも投稿できるので、チャットやメール、文書に貼らない。**

ワークフローは作った人のアカウントで動く。作った人が退職・異動するとワークフローが止まるため、作成者を控えておく（7章）。

### 5.2 テスト環境に反映する

```
cd C:\dev\message-system\backend\message-api
```

```
mvn package
```

```
cd C:\dev\message-system\terraform-test
```

```
terraform plan
```

plan で、**追加がシークレット1つ、変更が Lambda（環境変数とコード）だけ**であることを確かめる。削除（destroy）が出たら実行しない。

```
terraform apply
```

### 5.3 URL をシークレットに入れる

AWS コンソール（東京リージョン）→ Secrets Manager →「message-api-test/teams-webhook-url」→「シークレットの値を取得する」の近くの「編集」→「プレーンテキスト」を選び、**URL だけ**を貼って保存する（JSON の形にしない）。

### 5.4 自分の UPN を `Members-test` に入れる

UPN は、Teams で自分のアイコン →「プロフィール」に出るメールアドレスの形のもの（多くは `名前@gravityoffice365.onmicrosoft.com`）。Microsoft 365 管理センターの「ユーザー」でも確認できる。

AWS コンソール → DynamoDB →「項目を探索」→ `Members-test` → 自分の行を開く →「新しい属性の追加」→「文字列」→ 名前 `upn`、値に UPN →「保存」。

### 5.5 試す

画面（`frontend/.env.development.local` でテスト API を指す）から、伝言先を自分にして伝言を登録する。

| 確かめること | 期待 |
|---|---|
| 「99_テスト」にカードが出る | 出る |
| 自分にメンションの通知が来る | 来る |
| `upn` のない社員宛て | メンションなしでカードが出る |
| シークレットの値をわざと壊す | メールで届く（送り直し）。登録は完了する |

結果は `docs/テスト項目書.md` の K 章に書く。カードが出ないときは、Teams のワークフローの「実行履歴」と、Lambda のログ（`/aws/lambda/message-api-test`、`teamsWebhook status=` の行）を見る。

## 6. 担当者の作業（本番に反映する）

> **重要（2026-12-15）: 本番の Terraform の state（記録ファイル）が、この PC にありません**（`terraform/` に `terraform.tfstate` がない。`docs/リリース手順書.md` の要確認事項 1）。state がないまま `terraform/` で `apply` すると、既に本番にある資源（Lambda、API、表など）を「新しく作る」計画になり、衝突や破損のおそれがある。**state が手に入るまでは、下の 6.0 の手作業で反映する。** `terraform plan` で、追加が「シークレット1つ」だけ（Lambda の変更を除く）にならない場合は、`apply` しない。

### 6.0 手作業で反映する場合（本番。state がないとき）

迷惑番号のリリースと同じ考え方（`docs/リリース手順書（手作業版）.md`）。既存の資源は触らず、足すものだけを足す。変える前に、Lambda の今の環境変数の値と、設定を控える（画面の写し。URL などは写さない）。

1. **シークレットを作る**: Secrets Manager →「新しいシークレットを保存する」→「その他のシークレットのタイプ」→「プレーンテキスト」に、本番の Webhook の URL だけを貼る →名前は `message-api/teams-webhook-url`（管理者が付けた権限の対象と同じ名前）→ 保存。
2. **Lambda のコードを更新する**（`mvn package` で作った jar）: 
   ```
   aws lambda update-function-code --function-name message-api-tf --zip-file fileb://C:\dev\message-system\backend\message-api\target\message-api-1.0-SNAPSHOT.jar --publish --profile shift-prod --region ap-northeast-1
   ```
   （本番のコマンド。担当者が実行する。SnapStart のため、`--publish` が要る。既存の手作業版と同じ書き方）
3. **環境変数を足す**: Lambda `message-api-tf` →「設定」→「環境変数」→「編集」→ 既存の値は**変えず**に、`TEAMS_WEBHOOK_SECRET_ID` = `message-api/teams-webhook-url` を足す。まだ `NOTIFY_MODE` は足さない（メール方式のまま）。
4. **メール方式のまま動くことを確かめる**: 本番で伝言を1件登録 →「71_伝言メモ」に届く → テスト用の伝言を削除する。
5. **切り替える**: 環境変数に `NOTIFY_MODE` = `webhook` を足して保存する。
6. **確かめる**: 伝言を1件登録し、カードとメンションを確かめ、テスト用の伝言を削除する。
7. **元に戻すとき**: 環境変数 `NOTIFY_MODE` を削除（または `email`）にする。1秒で戻る。

SnapStart を使っているため、環境変数を変えた後は、新しい版（`--publish`）が使われているか未確認。反映されないときは、もう一度 `update-function-code --publish` を実行する（確認が必要）。

### 6.1 state が手に入ったとき（以前の手順）

テスト環境で 5.5 がすべて期待どおりになってから行う。本番の操作は担当者が行う（AI は実行しない）。

1. 「71_伝言メモ - 20_技術部」チャネルで、5.1 と同じ手順で Webhook を作る（名前の例: `伝言メモ通知`）。
2. 本番の `Members` に、各社員の `upn` を入れる（5.4 と同じ手順で、表は `Members`）。⚠ 本番の表への書き込み。
3. まず `email` のまま反映する（シークレットと権限だけ作る）。

   ```
   cd C:\dev\message-system\terraform
   ```

   ```
   terraform plan
   ```

   追加がシークレット1つ、変更が Lambda だけであることを確かめてから（本番も、5.0 の権限を、本番用シークレットの分まで頼んでおく）:

   ```
   terraform apply
   ```

4. Secrets Manager の「message-api/teams-webhook-url」に、本番の URL を入れる（5.3 と同じ）。
5. Webhook に切り替える。

   ```
   terraform plan -var="notify_mode=webhook"
   ```

   ```
   terraform apply -var="notify_mode=webhook"
   ```

   以後の apply でも `-var="notify_mode=webhook"` を付ける（付けないと `email` に戻る）。付け忘れを防ぐなら、`terraform/variables.tf` の既定値を `webhook` に変えるプルリクエストを別に出す。

6. 本番の画面で伝言を1件登録し、「71_伝言メモ」にカードが出ること、宛先にメンションが付くことを確かめ、テスト用の伝言を削除する。

**元に戻すとき:** `terraform apply`（`-var` なし）で `email` に戻る。

注意: このブランチには、迷惑番号・社員の管理の変更（`docs/リリース手順書.md`）も入っている。それらが本番にまだ出ていないと、plan にその分の追加も出る。**迷惑番号・社員の管理のリリースを先に済ませてから**、この手順を行う。plan に想定外の変更（特に削除）が出たら、apply せずに相談する。

## 7. 運用で気をつけること

- Webhook の URL は、パスワードと同じに扱う。漏れたら、Teams でワークフローを削除して作り直し、シークレットの値を差し替える。
- ワークフローは作成者のアカウントで動く。作成者の異動・退職の前に、別の人で作り直す。
- 社員を追加するときは、`upn` も入れる。UPN を間違えると、エラーにならず名前だけ出る（メンションの通知が飛ばない）。
- 通知の失敗は画面に出ない（今までと同じ）。Lambda のログの `teamsWebhook` の行で確認する。

## 8. 決めること・未確認のこと

| # | 内容 |
|---|---|
| 1 | 「社員の管理」画面で `upn` を入れられるようにするか。今回は作らず、コンソールで入れる案にした |
| 2 | メンションの名前に `memberName` を使うか、Teams の表示名にそろえるか。今回は `memberName`（Teams 側の表示名と違っても、通知は飛ぶ想定。**テスト環境で確認する**） |
| 3 | ワークフローを、誰のアカウント（または共有の仕組み）で作るか |
| 4 | 本番を `webhook` に切り替えた後、メールの送り直し（SES）をいつまで残すか |
| 5 | Workflows がメンションの書き方を受け付けるか（未確認。5.5 で確かめる） |
