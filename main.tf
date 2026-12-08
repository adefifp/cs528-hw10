variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "us-central1"
}

variable "zone_a" {
  type    = string
  default = "us-central1-a"
}

variable "zone_b" {
  type    = string
  default = "us-central1-b"
}

variable "data_bucket" {
  type        = string
  description = "Existing HW2 bucket with the files/ folder. Reused, not managed."
}

variable "sql_suffix" {
  type        = string
  description = "Suffix for the Cloud SQL instance name. Change it after a destroy, because Cloud SQL blocks reusing a name for about a week."
}

variable "db_password" {
  type      = string
  sensitive = true
  ephemeral = true
}

variable "db_password_version" {
  type    = number
  default = 1
}

provider "google" {
  project = var.project_id
  region  = var.region
}

locals {
  apis = [
    "compute.googleapis.com",
    "sqladmin.googleapis.com",
    "pubsub.googleapis.com",
    "secretmanager.googleapis.com",
    "logging.googleapis.com",
    "iam.googleapis.com",
  ]
  web_files      = ["server.py", "requirements-web.txt", "show_tables.py"]
  listener_files = ["listener.py", "client.py", "requirements-listener.txt"]
  web_zones = {
    a = var.zone_a
    b = var.zone_b
  }
}

resource "google_project_service" "apis" {
  for_each           = toset(local.apis)
  service            = each.value
  disable_on_destroy = false
}

resource "google_service_account" "web" {
  account_id   = "hw10-web-sa"
  display_name = "HW10 web servers"
  depends_on   = [google_project_service.apis]
}

resource "google_service_account" "listener" {
  account_id   = "hw10-listener-sa"
  display_name = "HW10 Pub/Sub listener"
  depends_on   = [google_project_service.apis]
}

resource "google_storage_bucket" "artifacts" {
  name                        = "${var.project_id}-hw10-artifacts"
  location                    = var.region
  uniform_bucket_level_access = true
  force_destroy               = true
}

resource "google_storage_bucket_object" "code" {
  for_each       = toset(concat(local.web_files, local.listener_files))
  bucket         = google_storage_bucket.artifacts.name
  name           = each.value
  source         = "${path.module}/${each.value}"
  source_md5hash = filemd5("${path.module}/${each.value}")
}

resource "google_storage_bucket_iam_member" "artifacts_web" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.web.email}"
}

resource "google_storage_bucket_iam_member" "artifacts_listener" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.listener.email}"
}

resource "google_storage_bucket_iam_member" "data_web" {
  bucket = var.data_bucket
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.web.email}"
}

resource "google_project_iam_member" "web_roles" {
  for_each = toset(["roles/logging.logWriter", "roles/cloudsql.client"])
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.web.email}"
}

resource "google_project_iam_member" "listener_logs" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.listener.email}"
}

resource "google_pubsub_topic" "forbidden" {
  name       = "hw10-forbidden-requests"
  depends_on = [google_project_service.apis]
}

resource "google_pubsub_subscription" "forbidden" {
  name                 = "hw10-forbidden-requests-sub"
  topic                = google_pubsub_topic.forbidden.id
  ack_deadline_seconds = 20
}

resource "google_pubsub_topic_iam_member" "web_publish" {
  topic  = google_pubsub_topic.forbidden.name
  role   = "roles/pubsub.publisher"
  member = "serviceAccount:${google_service_account.web.email}"
}

resource "google_pubsub_subscription_iam_member" "listener_subscribe" {
  subscription = google_pubsub_subscription.forbidden.name
  role         = "roles/pubsub.subscriber"
  member       = "serviceAccount:${google_service_account.listener.email}"
}

resource "google_sql_database_instance" "db" {
  name                = "hw10-sql-${var.sql_suffix}"
  database_version    = "MYSQL_8_0"
  region              = var.region
  deletion_protection = false

  settings {
    edition           = "ENTERPRISE"
    tier              = "db-f1-micro"
    availability_type = "ZONAL"
    disk_size         = 10

    ip_configuration {
      ipv4_enabled = true
    }

    backup_configuration {
      enabled = false
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_sql_database" "app" {
  name     = "hw10"
  instance = google_sql_database_instance.db.name
}

resource "google_sql_user" "app" {
  name                = "hw10-app"
  instance            = google_sql_database_instance.db.name
  host                = "%"
  password_wo         = var.db_password
  password_wo_version = var.db_password_version
}

resource "google_secret_manager_secret" "db_password" {
  secret_id = "hw10-db-password"

  replication {
    auto {}
  }

  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_version" "db_password" {
  secret                 = google_secret_manager_secret.db_password.id
  secret_data_wo         = var.db_password
  secret_data_wo_version = var.db_password_version
}

resource "google_secret_manager_secret_iam_member" "web_read" {
  secret_id = google_secret_manager_secret.db_password.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.web.email}"
}

resource "google_compute_firewall" "web_http" {
  name          = "hw10-allow-http"
  network       = "default"
  direction     = "INGRESS"
  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["hw10-web"]

  allow {
    protocol = "tcp"
    ports    = ["80"]
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_instance" "web" {
  for_each     = local.web_zones
  name         = "hw10-web-${each.key}"
  zone         = each.value
  machine_type = "e2-small"
  tags         = ["hw10-web"]

  allow_stopping_for_update = true

  boot_disk {
    auto_delete = true
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
    }
  }

  network_interface {
    network = "default"
    access_config {}
  }

  service_account {
    email  = google_service_account.web.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    startup-script   = file("${path.module}/startup-web.sh")
    artifacts-bucket = google_storage_bucket.artifacts.name
    data-bucket      = var.data_bucket
    topic-id         = google_pubsub_topic.forbidden.name
    db-instance      = google_sql_database_instance.db.connection_name
    db-name          = google_sql_database.app.name
    db-user          = google_sql_user.app.name
    db-secret        = google_secret_manager_secret.db_password.secret_id
  }

  depends_on = [
    google_storage_bucket_object.code,
    google_storage_bucket_iam_member.artifacts_web,
    google_storage_bucket_iam_member.data_web,
    google_project_iam_member.web_roles,
    google_pubsub_topic_iam_member.web_publish,
    google_secret_manager_secret_version.db_password,
    google_secret_manager_secret_iam_member.web_read,
  ]
}

resource "google_compute_instance" "listener" {
  name         = "hw10-listener"
  zone         = var.zone_a
  machine_type = "e2-small"

  allow_stopping_for_update = true

  boot_disk {
    auto_delete = true
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 10
    }
  }

  network_interface {
    network = "default"
    access_config {}
  }

  service_account {
    email  = google_service_account.listener.email
    scopes = ["cloud-platform"]
  }

  metadata = {
    startup-script   = file("${path.module}/startup-listener.sh")
    artifacts-bucket = google_storage_bucket.artifacts.name
    subscription-id  = google_pubsub_subscription.forbidden.name
  }

  depends_on = [
    google_storage_bucket_object.code,
    google_storage_bucket_iam_member.artifacts_listener,
    google_project_iam_member.listener_logs,
    google_pubsub_subscription_iam_member.listener_subscribe,
  ]
}

resource "google_compute_instance_group" "web" {
  for_each  = local.web_zones
  name      = "hw10-ig-${each.key}"
  zone      = each.value
  instances = [google_compute_instance.web[each.key].self_link]
}

resource "google_compute_region_health_check" "web" {
  name                = "hw10-hc"
  region              = var.region
  check_interval_sec  = 2
  timeout_sec         = 2
  healthy_threshold   = 2
  unhealthy_threshold = 2

  http_health_check {
    port         = 80
    request_path = "/health"
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_region_backend_service" "web" {
  name                  = "hw10-backend"
  region                = var.region
  load_balancing_scheme = "EXTERNAL"
  protocol              = "TCP"
  health_checks         = [google_compute_region_health_check.web.id]

  backend {
    group          = google_compute_instance_group.web["a"].id
    balancing_mode = "CONNECTION"
  }

  backend {
    group          = google_compute_instance_group.web["b"].id
    balancing_mode = "CONNECTION"
  }
}

resource "google_compute_address" "lb" {
  name       = "hw10-lb-ip"
  region     = var.region
  depends_on = [google_project_service.apis]
}

resource "google_compute_forwarding_rule" "web" {
  name                  = "hw10-forwarding-rule"
  region                = var.region
  load_balancing_scheme = "EXTERNAL"
  ip_protocol           = "TCP"
  port_range            = "80"
  ip_address            = google_compute_address.lb.address
  backend_service       = google_compute_region_backend_service.web.id
}

output "lb_ip" {
  value = google_compute_address.lb.address
}

output "sql_instance" {
  value = google_sql_database_instance.db.name
}

output "artifacts_bucket" {
  value = google_storage_bucket.artifacts.name
}
