# azurerm_resource_group_policy_assignment requires Microsoft.Authorization/
# policyAssignments/write, which Contributor does not include (403 AuthorizationFailed).
# Disabled by default; set to true after Resource Policy Contributor is granted.
variable "enable_tag_policy" {
  type        = bool
  default     = false
  description = "Create the require-purpose-tag policy assignment. Needs Resource Policy Contributor."
}
resource "azurerm_resource_group_policy_assignment" "require_purpose_tag" {
  count                = var.enable_tag_policy ? 1 : 0
  name                 = "require-purpose-tag"
  resource_group_id    = azurerm_resource_group.azad.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/871b6d14-10aa-478d-b590-94f262ecfa99"
  display_name         = "Require the purpose tag"
  description          = "Every resource in datenkrake-rg must carry a purpose tag."

  parameters = jsonencode({
    tagName = { value = "purpose" }
  })
}

# No CanNotDelete lock: it would block `tofu destroy`.
resource "azurerm_consumption_budget_resource_group" "azad" {
  name              = "${local.prefix}-budget"
  resource_group_id = azurerm_resource_group.azad.id
  amount            = 120
  time_grain        = "Monthly"

  time_period {
    # Azure rejects a Monthly budget whose start date precedes the current month, so the
    # start is truncated to YYYY-MM: stable for the whole month, no plan churn.
    start_date = "${formatdate("YYYY-MM", plantimestamp())}-01T00:00:00Z"
    end_date   = "2030-01-01T00:00:00Z"
  }

  notification {
    enabled        = true
    threshold      = 50
    operator       = "GreaterThan"
    threshold_type = "Actual"
    contact_emails = [var.alert_email]
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThan"
    threshold_type = "Forecasted"
    contact_emails = [var.alert_email]
  }
}
