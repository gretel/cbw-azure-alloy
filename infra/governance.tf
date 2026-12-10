# Governance, taught with two objects and no ongoing cost.
resource "azurerm_resource_group_policy_assignment" "require_purpose_tag" {
  name                 = "require-purpose-tag"
  resource_group_id    = azurerm_resource_group.azad.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/871b6d14-10aa-478d-b590-94f262ecfa99"
  display_name         = "Require the purpose tag"
  description          = "Every resource in datenkrake-rg must carry a purpose tag."

  parameters = jsonencode({
    tagName = { value = "purpose" }
  })
}

# No CanNotDelete lock: it would fail `tofu destroy`, which is an acceptance step.
resource "azurerm_consumption_budget_resource_group" "azad" {
  name              = "${local.prefix}-budget"
  resource_group_id = azurerm_resource_group.azad.id
  amount            = 120
  time_grain        = "Monthly"

  time_period {
    start_date = "2026-01-01T00:00:00Z"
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
