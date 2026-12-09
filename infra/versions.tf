terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
    cloudinit = {
      source  = "hashicorp/cloudinit"
      version = "~> 2.3"
    }
  }

  # Estado remoto en S3 (cifrado, versionado, privado) con bloqueo nativo.
  # El bucket se crea una sola vez, antes del primer init, con los comandos de
  # docs/aws/ARQUITECTURA.md (seccion "Como reproducirla"). El ID de cuenta no es secreto.
  backend "s3" {
    bucket       = "inventrack-tfstate-773636830577"
    key          = "produccion/terraform.tfstate"
    region       = "us-east-2"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "inventrack"
      Environment = "produccion"
      ManagedBy   = "terraform"
      Owner       = "jovany"
    }
  }
}
