data "archive_file" "archive_report_zip" {
  type        = "zip"
  source_file = "${path.module}/../archive/report_handler.py"
  output_path = "${path.module}/archive_report.zip"
}

# Execution role: Lambda may borrow it; it may send email + write logs
resource "aws_iam_role" "archive_report" {
  name = "ArchiveReport-tf-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "archive_report" {
  name = "ArchiveReportPolicy-tf"
  role = aws_iam_role.archive_report.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "SendInquiryEmail"
        Effect   = "Allow"
        Action   = "ses:SendEmail"
        Resource = [aws_ses_domain_identity.stemandstars.arn, "arn:aws:ses:us-east-1:288581186506:identity/brett.manzke@gmail.com"]
      },
      {
        Sid      = "WriteLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "*"
      },
      {
        Sid      = "S3Archive"
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.archive.arn
      }
    ]
  })
}

# The function itself
resource "aws_lambda_function" "archive_report" {
  function_name = "ArchiveReport-tf"
  role          = aws_iam_role.archive_report.arn
  handler       = "report_handler.lambda_handler"
  runtime       = "python3.12"

  filename         = data.archive_file.archive_report_zip.output_path
  source_code_hash = data.archive_file.archive_report_zip.output_base64sha256

  memory_size = 128
  timeout     = 30

  environment {
    variables = {
      RECIPIENT_EMAIL = "brett.manzke@gmail.com"
      SENDER_EMAIL = "inquiries@stemandstars.com"
      BUCKET_NAME = aws_s3_bucket.archive.bucket
    }
  }
}

# The schedule: EventBridge rings the bell monthly
resource "aws_cloudwatch_event_rule" "archive_report" {
  name                = "archive-report-monthly"
  schedule_expression = "cron(0 14 1 * ? *)"
}

resource "aws_cloudwatch_event_target" "archive_report" {
  rule = aws_cloudwatch_event_rule.archive_report.name
  arn  = aws_lambda_function.archive_report.arn
}

resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.archive_report.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.archive_report.arn
}