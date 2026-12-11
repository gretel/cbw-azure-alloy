resource "azurerm_lb" "azad" {
  name                = "${local.prefix}-lb"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  sku                 = "Standard"
  tags                = local.tags

  frontend_ip_configuration {
    name                 = "public"
    public_ip_address_id = azurerm_public_ip.lb.id
  }
}

# Backend pool: the two app hosts. The obs host has a public IP of its own and no
# association with this load balancer.
resource "azurerm_lb_backend_address_pool" "app" {
  name            = "app-pool"
  loadbalancer_id = azurerm_lb.azad.id
}

resource "azurerm_network_interface_backend_address_pool_association" "app" {
  for_each = local.app_ips

  network_interface_id    = azurerm_network_interface.app[each.key].id
  ip_configuration_name   = "internal"
  backend_address_pool_id = azurerm_lb_backend_address_pool.app.id
}

# HTTP probe on /healthz, port 8080. A TCP probe would report a process that accepts
# connections without answering as healthy.
resource "azurerm_lb_probe" "api" {
  name                = "http-healthz"
  loadbalancer_id     = azurerm_lb.azad.id
  protocol            = "Http"
  port                = 8080
  request_path        = "/healthz"
  interval_in_seconds = 15
  number_of_probes    = 2
}

resource "azurerm_lb_rule" "http" {
  name                           = "http"
  loadbalancer_id                = azurerm_lb.azad.id
  protocol                       = "Tcp"
  frontend_port                  = 80
  backend_port                   = 8080
  frontend_ip_configuration_name = "public"
  backend_address_pool_ids       = [azurerm_lb_backend_address_pool.app.id]
  probe_id                       = azurerm_lb_probe.api.id
  load_distribution              = "Default"
  idle_timeout_in_minutes        = 4
  disable_outbound_snat          = true
}

# Outbound rule for the app hosts: default outbound access was retired 2025-09-30 and
# the app hosts fetch apt packages at first boot. The obs host has a public IP and
# needs no rule.
resource "azurerm_lb_outbound_rule" "app" {
  name                     = "outbound"
  loadbalancer_id          = azurerm_lb.azad.id
  protocol                 = "All"
  backend_address_pool_id  = azurerm_lb_backend_address_pool.app.id
  allocated_outbound_ports = 1024

  frontend_ip_configuration {
    name = "public"
  }
}
