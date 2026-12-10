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

# Platform metric, no agent, no guest extension: fires when a VM is stopped or
# deallocated. Stopping just the API service is visible on the dashboard, not here.
resource "azurerm_monitor_metric_alert" "vm_down" {
  name                = "${local.prefix}-vm-down"
  resource_group_name = azurerm_resource_group.azad.name
  scopes              = [for vm in azurerm_linux_virtual_machine.app : vm.id]
  description         = "An application VM stopped reporting availability."
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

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

# "Configure log settings in Azure Monitor": one diagnostic setting, one table.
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
