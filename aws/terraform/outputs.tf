output "instance_id" {
  value = aws_instance.gpu.id
}

output "public_ip" {
  value = aws_instance.gpu.public_ip
}

output "instance_type" {
  value = local.p.instance_type
}

output "on_demand_usd_hour" {
  value = local.p.od_usd_hour
}

output "bucket" {
  value = aws_s3_bucket.live.id
}

output "live_limit_usd" {
  value = local.live_limit_usd
}

output "monitor_tunnel" {
  description = "The monitor at http://localhost:8080 and the learner's metrics at http://localhost:9100/metrics.json"
  value       = "ssh -i ~/.ssh/flotilla-aws -N -L 8080:127.0.0.1:8080 -L 9100:127.0.0.1:9100 ubuntu@${aws_instance.gpu.public_ip}"
}

output "vllm_args" {
  description = "The vLLM flags of the GPU profile (make refresh writes them to the instance's /etc/flotilla-live.env)"
  value       = local.p.vllm_args
}
