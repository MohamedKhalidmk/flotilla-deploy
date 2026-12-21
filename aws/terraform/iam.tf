# The instance's role: read its bundle and the HF token, write traces, read the stage, read spot prices,
# and stop itself (only an instance tagged with this project).
data "aws_iam_policy_document" "assume_ec2" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "gpu" {
  name               = "${var.project}-gpu"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

data "aws_iam_policy_document" "gpu" {
  statement {
    sid       = "Bucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.live.arn]
  }
  statement {
    sid       = "Objects"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.live.arn}/*"]
  }
  statement {
    sid     = "Params"
    actions = ["ssm:GetParameter"]
    resources = [
      "arn:aws:ssm:${var.region}:${data.aws_caller_identity.me.account_id}:parameter${var.hf_token_parameter}",
      aws_ssm_parameter.stage.arn,
    ]
  }
  statement {
    sid       = "DecryptParams" # the default aws/ssm key, only through SSM
    actions   = ["kms:Decrypt"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }
}

# Stop itself and nothing else: scoped to this one instance's ARN (a policy apart from the role's, since it names
# the instance, which needs the role first). Used by pause_self.sh (make pause, the learner's pause hook) and the guard.
data "aws_iam_policy_document" "stop_self" {
  statement {
    sid       = "StopSelf"
    actions   = ["ec2:StopInstances"]
    resources = [aws_instance.gpu.arn]
  }
}

resource "aws_iam_role_policy" "stop_self" {
  name   = "${var.project}-stop-self"
  role   = aws_iam_role.gpu.id
  policy = data.aws_iam_policy_document.stop_self.json
}

resource "aws_iam_role_policy" "gpu" {
  name   = "${var.project}-gpu"
  role   = aws_iam_role.gpu.id
  policy = data.aws_iam_policy_document.gpu.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.gpu.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" # Session Manager, a fallback to SSH
}

resource "aws_iam_instance_profile" "gpu" {
  name = "${var.project}-gpu"
  role = aws_iam_role.gpu.name
}
