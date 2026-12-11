resource "azurerm_log_analytics_workspace" "azad" {
  name                = "${local.prefix}-law"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

resource "azurerm_monitor_action_group" "class" {
  name                = "${local.prefix}-ag"
  resource_group_name = azurerm_resource_group.azad.name
  short_name          = "datenkrake"
  tags                = local.tags

  email_receiver {
    name                    = "instructor"
    email_address           = var.alert_email
    use_common_alert_schema = true
  }
}

# VmAvailabilityMetric: platform metric, no agent or guest extension. Fires when a VM is
# stopped or deallocated; a stopped API service does not trigger it.
resource "azurerm_monitor_metric_alert" "vm_down" {
  name                = "${local.prefix}-vm-down"
  resource_group_name = azurerm_resource_group.azad.name
  scopes              = [for vm in azurerm_linux_virtual_machine.app : vm.id]
  description         = "An application VM stopped reporting availability."
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  # azurerm 4.x requires both scope fields; without them the API returns
  # "targetResourceRegion property is missing or invalid".
  target_resource_type     = "Microsoft.Compute/virtualMachines"
  target_resource_location = azurerm_resource_group.azad.location

  criteria {
    metric_namespace = "Microsoft.Compute/virtualMachines"
    metric_name      = "VmAvailabilityMetric"
    aggregation      = "Average"
    operator         = "LessThan"
    threshold        = 1
  }

  action {
    action_group_id = azurerm_monitor_action_group.class.id
  }
}

# One diagnostic setting on the load balancer, to the Log Analytics workspace.
resource "azurerm_monitor_diagnostic_setting" "lb" {
  name                       = "to-law"
  target_resource_id         = azurerm_lb.azad.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.azad.id

  enabled_log {
    category = "LoadBalancerHealthEvent"
  }

  enabled_metric {
    category = "AllMetrics"
  }
}
