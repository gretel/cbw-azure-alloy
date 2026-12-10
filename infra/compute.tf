resource "random_password" "amg" {
  length  = 32
  special = false
}

resource "random_password" "hash_salt" {
  length  = 24
  special = false
}

resource "azurerm_network_interface" "obs" {
  name                = "${local.prefix}-nic-obs"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  tags                = local.tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.obs.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.obs_ip
    public_ip_address_id          = azurerm_public_ip.obs.id
  }
}

resource "azurerm_network_interface" "app" {
  for_each = local.app_ips

  name                = "${each.key}-nic"
  location            = azurerm_resource_group.azad.location
  resource_group_name = azurerm_resource_group.azad.name
  tags                = local.tags

  ip_configuration {
    name                          = "internal"
    subnet_id                     = azurerm_subnet.app.id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value
  }
}

resource "azurerm_linux_virtual_machine" "obs" {
  name                            = "${local.prefix}-obs"
  location                        = azurerm_resource_group.azad.location
  resource_group_name             = azurerm_resource_group.azad.name
  size                            = "Standard_B2pls_v2"
  admin_username                  = "datenkrake"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.obs.id]
  tags                            = local.tags

  admin_ssh_key {
    username   = "datenkrake"
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 32
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-26_04-lts"
    sku       = "server-arm64"
    version   = "latest"
  }

  custom_data = base64encode(templatefile("${path.module}/cloud-init/obs.yaml.tftpl", {
    loki_b64      = base64encode(file("${path.module}/files/loki.yml"))
    prom_b64      = base64encode(file("${path.module}/files/prometheus.yml"))
    loki_unit_b64 = base64encode(file("${path.module}/files/loki.override.conf"))
    prom_unit_b64 = base64encode(file("${path.module}/files/prometheus.override.conf"))
    assert_b64    = base64encode(file("${path.module}/files/obs-assert.sh"))
    caddy_b64 = base64encode(templatefile("${path.module}/files/Caddyfile.tftpl", {
      caddy_bcrypt_hash = random_password.amg.bcrypt_hash
    }))
  }))
}

resource "azurerm_linux_virtual_machine" "app" {
  for_each = local.app_ips

  name                            = each.key
  location                        = azurerm_resource_group.azad.location
  resource_group_name             = azurerm_resource_group.azad.name
  size                            = "Standard_B2pts_v2"
  admin_username                  = "datenkrake"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.app[each.key].id]
  tags                            = local.tags

  admin_ssh_key {
    username   = "datenkrake"
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 32
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-26_04-lts"
    sku       = "server-arm64"
    version   = "latest"
  }

  custom_data = base64encode(templatefile("${path.module}/cloud-init/app.yaml.tftpl", {
    host             = each.key
    api_b64          = base64encode(file("${path.module}/../app/api.py"))
    requirements_b64 = base64encode(file("${path.module}/../app/requirements.txt"))
    unit_b64         = base64encode(file("${path.module}/files/datenkrake-api.service"))
    assert_b64       = base64encode(file("${path.module}/files/app-assert.sh"))
    alloy_b64 = base64encode(templatefile("${path.module}/files/alloy.alloy.tftpl", {
      host      = each.key
      obs_ip    = local.obs_ip
      hash_salt = random_password.hash_salt.result
    }))
  }))
}
