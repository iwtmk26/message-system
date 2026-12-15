data "aws_iam_role" "lambda_role" {
  name = "message-api-role-g1obgy4b"
}

resource "aws_lambda_function" "message_api_tf" {

  function_name = "message-api-tf"

  filename = "../backend/message-api/target/message-api-1.0-SNAPSHOT.jar"

  source_code_hash = filebase64sha256(
    "../backend/message-api/target/message-api-1.0-SNAPSHOT.jar"
  )

  handler = "com.message.Handler::handleRequest"

  runtime = "java21"

  role = data.aws_iam_role.lambda_role.arn

  timeout = 60

  memory_size = 512

  publish = true

  snap_start {
    apply_on = "PublishedVersions"
  }

  environment {
    variables = {
      # 迷惑番号の表の名前（Messages・Members は、未設定のとき、今の名前が使われる）
      NUISANCE_TABLE = aws_dynamodb_table.nuisance.name
      TEAMS_EMAIL    = "c9453f82.gravityoffice365.onmicrosoft.com@jp.teams.ms"
      FROM_EMAIL     = "taketo.sato@gravityoffice365.onmicrosoft.com"
      # 通知方式（variables.tf の notify_mode）。webhook が失敗したら TEAMS_EMAIL へメールで送り直す
      NOTIFY_MODE             = var.notify_mode
      TEAMS_WEBHOOK_SECRET_ID = aws_secretsmanager_secret.teams_webhook.name
    }
  }
}

resource "aws_apigatewayv2_api" "message_api" {

  name          = "message-api-tf"
  protocol_type = "HTTP"

  cors_configuration {

    allow_origins = [
      "http://localhost:5173",
      "https://d11xxeftrnkpe5.cloudfront.net"
    ]

    allow_methods = [
      "GET",
      "POST",
      "PUT",
      "DELETE",
      "OPTIONS"
    ]

    allow_headers = [
      "content-type"
    ]

    max_age = 300
  }
}

resource "aws_apigatewayv2_integration" "message_api" {

  api_id = aws_apigatewayv2_api.message_api.id

  integration_type = "AWS_PROXY"

  integration_uri = aws_lambda_function.message_api_tf.invoke_arn

  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "post_messages" {

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = "POST /messages"

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

resource "aws_apigatewayv2_stage" "default" {

  api_id = aws_apigatewayv2_api.message_api.id

  name = "$default"

  auto_deploy = true
}

resource "aws_lambda_permission" "api_gateway" {

  statement_id = "AllowExecutionFromAPIGateway"

  action = "lambda:InvokeFunction"

  function_name = aws_lambda_function.message_api_tf.function_name

  principal = "apigateway.amazonaws.com"

  source_arn = "${aws_apigatewayv2_api.message_api.execution_arn}/*/*"
}

resource "aws_dynamodb_table" "messages" {

  name         = "Messages"
  billing_mode = "PAY_PER_REQUEST"

  hash_key = "messageId"

  attribute {
    name = "messageId"
    type = "S"
  }
}

resource "aws_ses_email_identity" "sender" {
  email = "taketo.sato@gravityoffice365.onmicrosoft.com"
}

resource "aws_s3_bucket" "frontend" {
  bucket = "message-system-frontend"
}

resource "aws_cloudfront_distribution" "frontend" {

  enabled             = true
  default_root_object = "index.html"

  origin {
    domain_name = aws_s3_bucket.frontend.bucket_regional_domain_name
    origin_id   = "frontend-s3"
  }

  default_cache_behavior {

    target_origin_id = "frontend-s3"

    viewer_protocol_policy = "redirect-to-https"

    allowed_methods = [
      "GET",
      "HEAD"
    ]

    cached_methods = [
      "GET",
      "HEAD"
    ]

    forwarded_values {
      query_string = false

      cookies {
        forward = "none"
      }
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

resource "aws_dynamodb_table" "members" {

  name         = "Members"
  billing_mode = "PAY_PER_REQUEST"

  hash_key = "memberId"

  attribute {
    name = "memberId"
    type = "S"
  }
}

resource "aws_apigatewayv2_route" "get_members" {

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = "GET /members"

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

# 社員を「非表示」にする・戻す（2026-11 追加。本番へは、担当者が plan → apply する）
resource "aws_apigatewayv2_route" "put_member" {

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = "PUT /members/{memberId}"

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

resource "aws_apigatewayv2_route" "get_messages" {

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = "GET /messages"

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

resource "aws_apigatewayv2_route" "get_message_by_id" {

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = "GET /messages/{messageId}"

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

resource "aws_apigatewayv2_route" "delete_messages" {

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = "DELETE /messages"

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

# =========================================================
# 迷惑番号（2026-10 追加）
# 本番へ反映するときは、docs/リリース手順書.md の手順に従う。
# =========================================================

resource "aws_dynamodb_table" "nuisance" {

  name         = "NuisanceNumbers"
  billing_mode = "PAY_PER_REQUEST"

  hash_key = "phoneNumber"

  attribute {
    name = "phoneNumber"
    type = "S"
  }
}

resource "aws_apigatewayv2_route" "nuisance" {

  for_each = toset([
    "GET /nuisance",
    "GET /nuisance/{phoneNumber}",
    "POST /nuisance",
    "PUT /nuisance/{phoneNumber}",
    "DELETE /nuisance/{phoneNumber}",
    "POST /nuisance/{phoneNumber}/logs",
  ])

  api_id = aws_apigatewayv2_api.message_api.id

  route_key = each.value

  target = "integrations/${aws_apigatewayv2_integration.message_api.id}"
}

# ------------------------------------------------------------
# Teams Workflows の Webhook URL の保管場所（Secrets Manager）
# 値（URL）は Terraform では入れない。担当者がコンソールか CLI で登録する。
# （Terraform に書くと、URL が state やリポジトリに残るため）
# ------------------------------------------------------------
resource "aws_secretsmanager_secret" "teams_webhook" {
  name        = "message-api/teams-webhook-url"
  description = "伝言メモ: Teams「71_伝言メモ」へ投稿する Workflows の Webhook URL"
}

# Lambda の実行ロール（Terraform 管理外の既存ロール）に、このシークレットを読む権限だけを足す
resource "aws_iam_role_policy" "read_teams_webhook" {
  name = "message-api-read-teams-webhook"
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
