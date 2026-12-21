# A small CPU-only AKS cluster in East US for the Flotilla API. Everything sits in one resource group, so
# `terraform destroy` leaves nothing behind.
terraform {
  required_version = ">= 1.6"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {
    resource_group {
      prevent_deletion_if_contains_resources = false # a demo group: load balancer leftovers go with it
    }
  }
  subscription_id                 = var.subscription_id
  resource_provider_registrations = "none" # the three it needs are registered already
}

variable "subscription_id" {
  type = string
}

variable "admin_ips" {
  type        = list(string)
  description = "Addresses that may reach the Kubernetes API: your own and the Google VM (the deploy runner)."
}

variable "location" {
  type    = string
  default = "eastus"
}

# 2 vCPU, 8 GB. The v5 sizes have no quota on this subscription; v6 has 10 vCPUs in East US (checked 2026-12-20).
variable "node_size" {
  type    = string
  default = "Standard_D2as_v6"
}

variable "node_count" {
  type    = number
  default = 2
}

resource "azurerm_resource_group" "flotilla" {
  name     = "flotilla-aks"
  location = var.location
  tags     = { app = "flotilla" }
}

resource "azurerm_kubernetes_cluster" "flotilla" {
  name                = "flotilla"
  location            = azurerm_resource_group.flotilla.location
  resource_group_name = azurerm_resource_group.flotilla.name
  dns_prefix          = "flotilla"
  sku_tier            = "Free" # no charge for the control plane

  default_node_pool {
    name            = "cpu"
    vm_size         = var.node_size
    node_count      = var.node_count
    os_disk_size_gb = 32
    upgrade_settings {
      max_surge = "1"
    }
  }

  identity {
    type = "SystemAssigned"
  }

  # Cilium enforces the chart's network policies: the API pods run programs a model wrote.
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
    load_balancer_profile {
      managed_outbound_ip_count = 1  # one known outgoing address, which AWS and Google allow
      idle_timeout_in_minutes   = 60 # a long answer sends no bytes for minutes
    }
  }

  api_server_access_profile {
    authorized_ip_ranges = [for ip in var.admin_ips : "${ip}/32"]
  }
}

data "azurerm_public_ip" "outgoing" {
  name                = reverse(split("/", tolist(azurerm_kubernetes_cluster.flotilla.network_profile[0].load_balancer_profile[0].effective_outbound_ips)[0]))[0]
  resource_group_name = azurerm_kubernetes_cluster.flotilla.node_resource_group
}

output "outgoing_ip" {
  value = data.azurerm_public_ip.outgoing.ip_address
}

output "kubeconfig_command" {
  value = "az aks get-credentials -g ${azurerm_resource_group.flotilla.name} -n ${azurerm_kubernetes_cluster.flotilla.name} -f ~/.kube/flotilla-azure.yaml"
}
