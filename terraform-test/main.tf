# テスト環境。本番（../terraform）とは別の state で管理する。
# 本番の資源（SES の検証済みID、S3、CloudFront など）は作らない。

locals {
  name = "message-api-test"
}

# 本番と同じ実行ロールを使う。
# このロールが Messages-test / Members-test に書き込めるかは未確認（docs/環境分離設計.md）。
data "aws_iam_role" "lambda_role" {
  name = "message-api-role-g1obgy4b"
}

resource "aws_dynamodb_table" "messages" {
  name         = "Messages-test"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "messageId"

  attribute {
    name = "messageId"
    type = "S"
  }
}

resource "aws_dynamodb_table" "members" {
  name         = "Members-test"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "memberId"

  attribute {
    name = "memberId"
    type = "S"
  }
}

resource "aws_dynamodb_table" "nuisance" {
  name         = "NuisanceNumbers-test"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "phoneNumber"

  attribute {
    name = "phoneNumber"
    type = "S"
  }
}

resource "aws_lambda_function" "api" {
  function_name = local.name

  filename         = "../backend/message-api/target/message-api-1.0-SNAPSHOT.jar"
  source_code_hash = filebase64sha256("../backend/message-api/target/message-api-1.0-SNAPSHOT.jar")

  handler = "com.message.Handler::handleRequest"
  runtime = "java21"
  role    = data.aws_iam_role.lambda_role.arn

  timeout     = 60
  memory_size = 512

  # テストでは SnapStart を使わない（費用を避ける）

  environment {
    variables = {
      MESSAGES_TABLE = aws_dynamodb_table.messages.name
      MEMBERS_TABLE  = aws_dynamodb_table.members.name
      NUISANCE_TABLE = aws_dynamodb_table.nuisance.name
      # 99_テスト - 20_技術部
      TEAMS_EMAIL = "371a9bd5.gravityoffice365.onmicrosoft.com@jp.teams.ms"
      # SES で検証済みのアドレスであること（コンソールで検証する。この stack では作らない）
      # Teams のアイコンが出るよう、Teams 組織のアドレスにする
      FROM_EMAIL = "mako.iwata@gravityoffice365.onmicrosoft.com"
      # テストは Webhook で通知する（失敗したら TEAMS_EMAIL へメールで送り直す）
      NOTIFY_MODE             = "webhook"
      TEAMS_WEBHOOK_SECRET_ID = aws_secretsmanager_secret.teams_webhook.name
    }
  }
}

resource "aws_apigatewayv2_api" "api" {
  name          = local.name
  protocol_type = "HTTP"

  cors_configuration {
    # テストは自分のPCの画面からだけ使う
    allow_origins = ["http://localhost:5173"]
    allow_methods = ["GET", "POST", "PUT", "DELETE", "OPTIONS"]
    allow_headers = ["content-type"]
    max_age       = 300
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "routes" {
  for_each = toset([
    "GET /members",
    "PUT /members/{memberId}",
    "GET /messages",
    "GET /messages/{messageId}",
    "DELETE /messages",
    "POST /messages",
    "GET /nuisance",
    "GET /nuisance/{phoneNumber}",
    "POST /nuisance",
    "PUT /nuisance/{phoneNumber}",
    "DELETE /nuisance/{phoneNumber}",
    "POST /nuisance/{phoneNumber}/logs",
  ])

  api_id    = aws_apigatewayv2_api.api.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.api.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowExecutionFromAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.api.execution_arn}/*/*"
}

# ------------------------------------------------------------
# Teams Workflows の Webhook URL（「99_テスト」へ投稿するもの）の保管場所
# 値（URL）は Terraform では入れない。担当者がコンソールか CLI で登録する。
# ------------------------------------------------------------
resource "aws_secretsmanager_secret" "teams_webhook" {
  name        = "message-api-test/teams-webhook-url"
  description = "伝言メモ（テスト）: Teams「99_テスト」へ投稿する Workflows の Webhook URL"
  # テスト用なので、消したらすぐ消えるようにする（同じ名前で作り直せるように）
  recovery_window_in_days = 0
}

# 実行ロールは本番と共用。このポリシーは「テスト用シークレットを読む」だけを足す
resource "aws_iam_role_policy" "read_teams_webhook" {
  name = "message-api-test-read-teams-webhook"
  role = data.aws_iam_role.lambda_role.name

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = aws_secretsmanager_secret.teams_webhook.arn
    }]
  })
}
