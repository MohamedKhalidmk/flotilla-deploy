# Pin Terraform and the Google provider; state stays local (terraform.tfstate in this folder) for now.
terraform {
  required_version = ">= 1.6"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
  }
}

# Google provider: which project and region to work in; billing_project lets the Budgets API run with user credentials.
provider "google" {
  project               = var.project_id
  region                = var.region
  zone                  = var.zone
  billing_project       = var.project_id
  user_project_override = true
}

# Firewall: allow SSH (22) and the Kubernetes API (6443) only from your IP, only to VMs tagged flotilla-k3s.
resource "google_compute_firewall" "k3s_admin" {
  name          = "flotilla-k3s-admin"
  network       = "default"
  direction     = "INGRESS"
  source_ranges = ["${var.my_ip}/32"]
  target_tags   = ["flotilla-k3s"]

  allow {
    protocol = "tcp"
    ports    = ["22", "6443"]
  }
}

# The default network lets the whole internet reach SSH and RDP on every VM. This rule closes both on this VM; the rule
# above (priority 1000) comes first, so your own address still gets SSH.
resource "google_compute_firewall" "k3s_no_public_admin" {
  name          = "flotilla-k3s-no-public-admin"
  network       = "default"
  direction     = "INGRESS"
  priority      = 2000
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["flotilla-k3s"]

  deny {
    protocol = "tcp"
    ports    = ["22", "3389"]
  }
}

# The hub (metrics in, router policy out) on 8443, TLS with client certificates: from Azure's outgoing address and you.
resource "google_compute_firewall" "k3s_hub" {
  count         = length(var.hub_clients) > 0 ? 1 : 0
  name          = "flotilla-k3s-hub"
  network       = "default"
  direction     = "INGRESS"
  source_ranges = [for ip in var.hub_clients : "${ip}/32"]
  target_tags   = ["flotilla-k3s"]

  allow {
    protocol = "tcp"
    ports    = ["8443"]
  }
}

# Static external IP for the VM, so it keeps its address across stop/start and rebuilds. Setting `address` to the
# VM's current ephemeral IP promotes that IP in place (same address: kubeconfig, k3s certificate and firewall stay valid).
resource "google_compute_address" "k3s" {
  name         = "flotilla-k3s-ip"
  region       = var.region
  address_type = "EXTERNAL"
  address      = var.static_ip
}

# The VM: Ubuntu 24.04 on n2-standard-4, nested virtualization on, k3s installed by the startup script.
resource "google_compute_instance" "k3s" {
  name         = "flotilla-k3s"
  machine_type = var.machine_type
  zone         = var.zone
  tags         = ["flotilla-k3s"]
  labels       = { app = "flotilla", managed-by = "terraform" }

  # Lets VMs (Firecracker microVMs later) run inside this VM.
  advanced_machine_features {
    enable_nested_virtualization = true
  }

  # 30 GB balanced SSD boot disk from the official Ubuntu 24.04 LTS image; deleted with the VM.
  boot_disk {
    auto_delete = true
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 30
      type  = "pd-balanced"
    }
  }

  # Default network, public IP from the static address above.
  network_interface {
    network = "default"
    access_config {
      nat_ip = google_compute_address.k3s.address
    }
  }

  # Your SSH key, and the script that installs k3s on first boot.
  metadata = {
    ssh-keys = "${var.ssh_user}:${trimspace(file(pathexpand(var.ssh_public_key_path)))}"
  }
  metadata_startup_script = file("${path.module}/startup-k3s.sh")

  # Plain on-demand VM; stop or destroy it when not in use.
  scheduling {
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
  }

  # A changed startup script only matters on a rebuild; never replace the running VM for it.
  lifecycle {
    ignore_changes = [metadata_startup_script]
  }
}

# Budget alert on this project: emails billing admins at 50 %, 90 % and 100 % of the monthly amount.
resource "google_billing_budget" "flotilla" {
  billing_account = var.billing_account_id
  display_name    = "flotilla-k3s-monthly"

  # Count usage before credits, so the alert tracks how fast the credit is being used.
  budget_filter {
    projects               = ["projects/${var.project_number}"]
    credit_types_treatment = "EXCLUDE_ALL_CREDITS"
  }

  # The monthly amount the thresholds are measured against.
  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(var.budget_amount)
    }
  }

  # Alert thresholds, as fractions of the amount.
  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.9
  }
  threshold_rules {
    threshold_percent = 1.0
  }
}
