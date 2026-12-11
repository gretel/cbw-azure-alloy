output "lb_url" {
  value = "http://${azurerm_public_ip.lb.ip_address}"
}

output "lb_ip" {
  value = azurerm_public_ip.lb.ip_address
}

output "obs_ip" {
  value       = azurerm_public_ip.obs.ip_address
  description = "The observability host's own public IP: SSH, Loki 3100 and Prometheus 9090."
}

output "amg_basic_auth_password" {
  value     = random_password.amg.result
  sensitive = true
}

output "hash_salt" {
  value     = random_password.hash_salt.result
  sensitive = true
}

output "ssh_jump" {
  value = "ssh -J datenkrake@${azurerm_public_ip.obs.ip_address} datenkrake@10.20.2.4"
}

output "ssh_obs" {
  value = "ssh datenkrake@${azurerm_public_ip.obs.ip_address}"
}

output "log_analytics_workspace" {
  value = azurerm_log_analytics_workspace.azad.name
}

output "student_group_object_id" {
  value = var.student_group_object_id
}

output "bootstrap_amg" {
  value = "scripts/bootstrap-amg.sh --lb-ip ${azurerm_public_ip.lb.ip_address} --obs-ip ${azurerm_public_ip.obs.ip_address}"
}

output "kql_demo" {
  value = "AzureDiagnostics | where Category == 'LoadBalancerHealthEvent' | take 20"
}
