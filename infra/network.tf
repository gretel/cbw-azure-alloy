locals {
  prefix   = "datenkrake"
  location = "germanywestcentral"
  tags = {
    project   = "datenkrake"
    owner     = "team-strassow"
    purpose   = "az-104-azad"
    ephemeral = "true"
  }
  obs_ip  = "10.20.1.4"
  app_ips = { datenkrake-app1 = "10.20.2.4", datenkrake-app2 = "10.20.2.5" }
}

resource "azurerm_resource_group" "azad" {
  name     = "${local.prefix}-rg"
  location = local.location
  tags     = local.tags
}

resource "azurerm_virtual_network" "azad" {
  name                = "${local.prefix}-vnet"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  address_space       = ["10.20.0.0/16"]
  tags                = local.tags
}

resource "azurerm_subnet" "obs" {
  name                 = "snet-obs"
  resource_group_name  = azurerm_resource_group.azad.name
  virtual_network_name = azurerm_virtual_network.azad.name
  address_prefixes     = ["10.20.1.0/24"]
}

resource "azurerm_subnet" "app" {
  name                 = "snet-app"
  resource_group_name  = azurerm_resource_group.azad.name
  virtual_network_name = azurerm_virtual_network.azad.name
  address_prefixes     = ["10.20.2.0/24"]
}

resource "azurerm_network_security_group" "obs" {
  name                = "${local.prefix}-nsg-obs"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  tags                = local.tags

  security_rule {
    name                       = "ssh-operator"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = var.operator_ip_cidr
    destination_address_prefix = "*"
  }

  # Grafana reads Loki and Prometheus through Caddy. Open until the shared
  # instance has a deterministic outbound IP (see README).
  security_rule {
    name                       = "amg-loki"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3100"
    source_address_prefixes    = var.amg_outbound_cidrs
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "amg-prometheus"
    priority                   = 201
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "9090"
    source_address_prefixes    = var.amg_outbound_cidrs
    destination_address_prefix = "*"
  }

  # Alloy on the two app hosts pushes to Loki's internal port. Without this the
  # pipeline is silent and the demo has no data.
  security_rule {
    name                       = "loki-push-from-apps"
    priority                   = 300
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3101"
    source_address_prefix      = "10.20.2.0/24"
    destination_address_prefix = "*"
  }
}

resource "azurerm_network_security_group" "app" {
  name                = "${local.prefix}-nsg-app"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  tags                = local.tags

  # Health probes arrive from the Azure platform address, not from our subnet.
  security_rule {
    name                       = "lb-probe"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "8080"
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "scrape-to-prometheus-obs"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "8080"
    source_address_prefix      = "10.20.1.0/24"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "scrape-node-exporter"
    priority                   = 201
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "9100"
    source_address_prefix      = "10.20.1.0/24"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "scrape-alloy-self"
    priority                   = 202
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "12345"
    source_address_prefix      = "10.20.1.0/24"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "ssh-from-obs"
    priority                   = 300
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = "10.20.1.0/24"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "obs" {
  subnet_id                 = azurerm_subnet.obs.id
  network_security_group_id = azurerm_network_security_group.obs.id
}

resource "azurerm_subnet_network_security_group_association" "app" {
  subnet_id                 = azurerm_subnet.app.id
  network_security_group_id = azurerm_network_security_group.app.id
}

resource "azurerm_public_ip" "lb" {
  name                = "${local.prefix}-pip-lb"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}

resource "azurerm_public_ip" "obs" {
  name                = "${local.prefix}-pip-obs"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}
