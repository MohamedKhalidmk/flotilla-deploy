# AWS Budget on the credit: email at 50, 80 and 90% of actual spend, and a budget action that stops the GPU
# instance at the live limit (85%). Credits are excluded from the cost, or the spend would read $0.
# Budgets lag AWS billing by up to a day, so this is the backstop: the guard on the instance (instance/guard.py)
# stops it within a minute of the limit. Pricing: the first two action-enabled budgets are free.
resource "aws_budgets_budget" "credit" {
  name              = var.project
  budget_type       = "COST"
  limit_amount      = tostring(var.credit_usd)
  limit_unit        = "USD"
  time_unit         = "ANNUALLY"
  time_period_start = var.budget_start

  cost_types {
    include_credit  = false
    include_refund  = false
    include_support = true
    include_tax     = true
  }

  dynamic "notification" {
    for_each = [50, 80, 90]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }

  # A forecast warning too, so a run on pace to pass the credit shows up before it does.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}

data "aws_iam_policy_document" "assume_budgets" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "budget_action" {
  name               = "${var.project}-budget-action"
  assume_role_policy = data.aws_iam_policy_document.assume_budgets.json
}

resource "aws_iam_role_policy_attachment" "budget_action" {
  role       = aws_iam_role.budget_action.name
  policy_arn = "arn:aws:iam::aws:policy/AWSBudgetsActions_RolePolicyForResourceAdministrationWithSSM"
}

resource "aws_budgets_budget_action" "stop_gpu" {
  budget_name        = aws_budgets_budget.credit.name
  action_type        = "RUN_SSM_DOCUMENTS"
  approval_model     = "AUTOMATIC"
  notification_type  = "ACTUAL"
  execution_role_arn = aws_iam_role.budget_action.arn

  action_threshold {
    action_threshold_type  = "PERCENTAGE"
    action_threshold_value = floor((1 - var.final_reserve_share) * 100 + 0.5)
  }

  definition {
    ssm_action_definition {
      action_sub_type = "STOP_EC2_INSTANCES"
      region          = var.region
      instance_ids    = [aws_instance.gpu.id]
    }
  }

  subscriber {
    address           = var.alert_email
    subscription_type = "EMAIL"
  }
}
