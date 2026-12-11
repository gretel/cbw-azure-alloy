locals {
  prefix = "datenkrake"
  # Region selection, checked 2026-12-10 with az vm list-skus, az vm list-usage and
  # deploys:
  #  - germanywestcentral: NotAvailableForSubscription for every general-purpose size,
  #    x64 and Arm64.
  #  - uksouth: B2pls_v2, D1ps_v7 and D1pls_v7 fail at deploy with SkuNotAvailable.
  #  - swedencentral: deploys, with a quota of 4 Total Regional Cores.
  location = "swedencentral"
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

  # No lb-probe rule: the load balancer has no rule that targets obs.

  # Grafana reaches loki and prometheus through caddy. The source is open because the
  # shared instance has no fixed outbound IP.
  #
  # source_address_prefix, singular: Azure accepts '*' and service tags there, but
  # rejects both in the plural source_address_prefixes when the rules are inline in the
  # NSG as they are here (SecurityRuleParameterContainsUnsupportedValue, 400).
  security_rule {
    name                       = "amg-loki"
    priority                   = 200
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "3100"
    source_address_prefix      = var.amg_outbound_cidrs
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
    source_address_prefix      = var.amg_outbound_cidrs
    destination_address_prefix = "*"
  }

  # alloy on both app hosts pushes to loki on 3101 over the VNet. Without this rule
  # loki receives nothing.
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

  # The load balancer preserves the client address, so port-80 traffic arrives with the
  # caller's public IP and does not match the platform probe rule below. Without this
  # rule those requests are dropped while the probe keeps passing.
  security_rule {
    name                       = "http-from-internet"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "8080"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }

  # Health probes originate from the Azure platform address, not from the app subnet.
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

# obs has a dedicated public IP. Sharing the load balancer address would require an SSH
# rule on the balancer, a TCP probe on port 22 and pool membership for outbound SNAT.
resource "azurerm_public_ip" "obs" {
  name                = "${local.prefix}-pip-obs"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  allocation_method   = "Static"
  sku                 = "Standard"
  tags                = local.tags
}
