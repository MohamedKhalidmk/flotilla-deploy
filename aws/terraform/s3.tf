# One private bucket: the instance bundle (bundle/), every run's trace rows and full traces (traces/, full/),
# the guard's spend ledger (guard/) and the learner's checkpoints if it writes them under /data/learner (learner/).
resource "aws_s3_bucket" "live" {
  bucket        = local.bucket
  force_destroy = false # make down keeps the bucket and its traces; delete it by hand when done
}

resource "aws_s3_bucket_public_access_block" "live" {
  bucket                  = aws_s3_bucket.live.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "live" {
  bucket = aws_s3_bucket.live.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "live" {
  bucket = aws_s3_bucket.live.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "live" {
  bucket = aws_s3_bucket.live.id
  versioning_configuration {
    status = "Enabled" # a bad sync cannot erase traces
  }
}

# The files the instance runs: aws/instance, aws/smoke and the Makefile.
locals {
  bundle_files = merge(
    { for f in fileset("${path.module}/../instance", "**") : "instance/${f}" => "${path.module}/../instance/${f}" },
    { for f in fileset("${path.module}/../smoke", "**") : "smoke/${f}" => "${path.module}/../smoke/${f}" },
    { "Makefile" = "${path.module}/../Makefile" }, # make pause on the instance (the learner's pause hook)
  )
}

resource "aws_s3_object" "bundle" {
  for_each = { for k, v in local.bundle_files : k => v if !strcontains(k, "__pycache__") }
  bucket   = aws_s3_bucket.live.id
  key      = "bundle/${each.key}"
  source   = each.value
  etag     = filemd5(each.value)
}
