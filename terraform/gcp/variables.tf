# Google Cloud project that owns everything below (the credit-funded project).
variable "project_id" {
  type        = string
  description = "Google Cloud project ID."
}

# Project number (gcloud projects describe PROJECT_ID --format='value(projectNumber)'); the budget filter needs it.
variable "project_number" {
  type        = string
  description = "Google Cloud project number."
}

# Billing account the budget alert is attached to (format XXXXXX-XXXXXX-XXXXXX).
variable "billing_account_id" {
  type        = string
  description = "Billing account ID for the budget alert."
}

# Your public IP; SSH and the Kubernetes API accept traffic only from here.
variable "my_ip" {
  type        = string
  description = "Your current public IPv4 address, without /32."
}

# Region for the VM; us-west1 is Oregon.
variable "region" {
  type    = string
  default = "us-west1"
}

# Zone inside the region; N2 machines are available in us-west1-b.
variable "zone" {
  type    = string
  default = "us-west1-b"
}

# 4 vCPU / 16 GB Intel machine; N2 supports nested virtualization (needed by Firecracker).
variable "machine_type" {
  type    = string
  default = "n2-standard-4"
}

# Linux user created on the VM for SSH.
variable "ssh_user" {
  type    = string
  default = "flotilla"
}

# Public half of the SSH key you log in with (the private key never leaves your Mac); a key without a passphrase lets scripts use it.
variable "ssh_public_key_path" {
  type    = string
  default = "~/.ssh/id_ed25519.pub"
}

# Monthly budget in the billing account's currency; alerts go to billing admins at 50/90/100 %.
variable "budget_amount" {
  type    = number
  default = 50
}

# Currency of the billing account (must match it, or the budget is rejected).
variable "budget_currency" {
  type    = string
  default = "CAD"
}

# The static external IP to keep; set it to the VM's current IP to promote that one, or leave null for a new address.
variable "static_ip" {
  type    = string
  default = null
}

# Addresses that may reach the hub's TLS port (AKS's outgoing IP, your own); empty keeps the port closed.
variable "hub_clients" {
  type    = list(string)
  default = []
}
