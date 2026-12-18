resource "aws_cognito_user_pool" "demo" {
  name                = "${var.name_prefix}-users"
  user_pool_tier      = "LITE"
  deletion_protection = "INACTIVE"

  username_configuration { case_sensitive = false }
  admin_create_user_config { allow_admin_create_user_only = true }

  password_policy {
    minimum_length                   = 14
    require_lowercase                = true
    require_numbers                  = true
    require_symbols                  = true
    require_uppercase                = true
    temporary_password_validity_days = 1
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "admin_only"
      priority = 1
    }
  }
}

resource "aws_cognito_user_pool_domain" "demo" {
  domain                = "${var.name_prefix}-${var.aws_account_id}"
  user_pool_id          = aws_cognito_user_pool.demo.id
  managed_login_version = 1
}

resource "aws_cognito_resource_server" "api" {
  identifier   = "fraud-api"
  name         = "Fraud demo API"
  user_pool_id = aws_cognito_user_pool.demo.id

  scope {
    scope_name        = "access"
    scope_description = "Use the synthetic fraud API"
  }
}

resource "aws_cognito_user_pool_client" "browser" {
  name                                 = "${var.name_prefix}-browser"
  user_pool_id                         = aws_cognito_user_pool.demo.id
  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = concat(["openid"], tolist(aws_cognito_resource_server.api.scope_identifiers))
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = ["${local.frontend_origin}/auth/callback"]
  logout_urls                          = ["${local.frontend_origin}/"]
  prevent_user_existence_errors        = "ENABLED"
  enable_token_revocation              = true
  explicit_auth_flows                  = ["ALLOW_REFRESH_TOKEN_AUTH"]
  access_token_validity                = 15
  id_token_validity                    = 15
  refresh_token_validity               = 1

  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }
}

resource "aws_cognito_user_group" "analysts" {
  name         = "analysts"
  description  = "Synthetic fraud demo reviewers"
  user_pool_id = aws_cognito_user_pool.demo.id
}

resource "aws_apigatewayv2_api" "demo" {
  name          = "${var.name_prefix}-transactions"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins  = [local.frontend_origin]
    allow_methods  = ["GET", "POST", "OPTIONS"]
    allow_headers  = ["Authorization", "Content-Type", "Idempotency-Key", "X-Correlation-Id"]
    expose_headers = ["Location", "Idempotency-Replayed", "X-Correlation-Id", "Retry-After"]
    max_age        = 300
  }
}

resource "aws_apigatewayv2_authorizer" "browser" {
  api_id           = aws_apigatewayv2_api.demo.id
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]
  name             = "cognito-access-token"

  jwt_configuration {
    issuer   = local.cognito_issuer
    audience = [aws_cognito_user_pool_client.browser.id]
  }
}

resource "aws_apigatewayv2_integration" "java" {
  api_id                 = aws_apigatewayv2_api.demo.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.java.invoke_arn
  integration_method     = "POST"
  payload_format_version = "2.0"
  timeout_milliseconds   = 16000
}

locals {
  routes = {
    "GET /health"                    = false
    "GET /transactions"              = true
    "POST /transactions"             = true
    "GET /transactions/{id}"         = true
    "GET /alerts"                    = true
    "POST /transactions/{id}/review" = true
  }
}

resource "aws_apigatewayv2_route" "demo" {
  for_each             = local.routes
  api_id               = aws_apigatewayv2_api.demo.id
  route_key            = each.key
  target               = "integrations/${aws_apigatewayv2_integration.java.id}"
  authorization_type   = each.value ? "JWT" : "NONE"
  authorizer_id        = each.value ? aws_apigatewayv2_authorizer.browser.id : null
  authorization_scopes = each.value ? [local.scope] : null
}

resource "aws_lambda_permission" "http_api" {
  for_each       = local.routes
  statement_id   = "Api-${replace(replace(replace(each.key, "{id}", "id"), " /", "-"), "/", "-")}"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.java.function_name
  principal      = "apigateway.amazonaws.com"
  source_account = var.aws_account_id
  source_arn     = "${aws_apigatewayv2_api.demo.execution_arn}/$default/${replace(replace(each.key, " /", "/"), "{id}", "*")}"
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/http-api/${var.name_prefix}"
  retention_in_days = 7
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.demo.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = var.use_reserved_concurrency ? 10 : 4
    throttling_burst_limit = var.use_reserved_concurrency ? 20 : 4
  }

  route_settings {
    route_key              = aws_apigatewayv2_route.demo["GET /health"].route_key
    throttling_rate_limit  = 2
    throttling_burst_limit = var.use_reserved_concurrency ? 4 : 2
  }

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api.arn
    format = jsonencode({
      requestId = "$context.requestId"
      route     = "$context.routeKey"
      status    = "$context.status"
      latencyMs = "$context.responseLatency"
    })
  }
}
