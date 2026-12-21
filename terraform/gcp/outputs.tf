# Public IP of the VM (ephemeral: it changes if the VM is stopped and started).
output "public_ip" {
  value = google_compute_instance.k3s.network_interface[0].access_config[0].nat_ip
}

# Command to SSH into the VM.
output "ssh_command" {
  value = "ssh -i ${trimsuffix(var.ssh_public_key_path, ".pub")} ${var.ssh_user}@${google_compute_instance.k3s.network_interface[0].access_config[0].nat_ip}"
}

# Command that copies the k3s kubeconfig to your Mac with the server set to the public IP.
output "fetch_kubeconfig" {
  value = "ssh -i ${trimsuffix(var.ssh_public_key_path, ".pub")} ${var.ssh_user}@${google_compute_instance.k3s.network_interface[0].access_config[0].nat_ip} sudo cat /etc/rancher/k3s/k3s.yaml | sed 's/127.0.0.1/${google_compute_instance.k3s.network_interface[0].access_config[0].nat_ip}/' > ~/.kube/flotilla-gcp.yaml"
}
