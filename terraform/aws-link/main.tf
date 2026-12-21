# What the other clouds need on the AWS side: a fixed address for the GPU instance and one open port (8443, TLS with
# client certificates) for Azure's outgoing address and the Google VM. The instance itself is only read here, never
# managed, so no plan in this folder can replace, stop or destroy it.
terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = "us-east-1"
  default_tags { tags = { Project = "flotilla-link" } }
}

variable "instance_id" {
  type        = string
  description = "The GPU instance (aws/terraform, stack l40s)."
}

variable "allowed_ips" {
  type        = list(string)
  description = "Addresses that may reach vLLM's TLS port: the AKS cluster's outgoing IP and the Google VM."
}

data "aws_instance" "gpu" {
  instance_id = var.instance_id
}

data "aws_subnet" "gpu" {
  id = data.aws_instance.gpu.subnet_id
}

resource "aws_eip" "gpu" {
  domain = "vpc"
}

resource "aws_eip_association" "gpu" {
  allocation_id = aws_eip.gpu.id
  instance_id   = data.aws_instance.gpu.id
}

resource "aws_security_group" "link" {
  name        = "flotilla-link"
  description = "vLLM over TLS with client certificates, from the other two clouds only"
  vpc_id      = data.aws_subnet.gpu.vpc_id

  dynamic "ingress" {
    for_each = toset(var.allowed_ips)
    content {
      from_port   = 8443
      to_port     = 8443
      protocol    = "tcp"
      cidr_blocks = ["${ingress.value}/32"]
    }
  }
}

resource "aws_network_interface_sg_attachment" "link" {
  security_group_id    = aws_security_group.link.id
  network_interface_id = data.aws_instance.gpu.network_interface_id
}

output "address" {
  value = aws_eip.gpu.public_ip
}
