output "instance_id" {
  description = "EC2 instance ID (use with SSM Session Manager)."
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IP of the instance (changes if the instance is replaced)."
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "URL of the app."
  value       = "http://${aws_instance.app.public_ip}:${var.host_port}/"
}

output "log_group" {
  description = "CloudWatch log group holding container logs."
  value       = aws_cloudwatch_log_group.app.name
}
