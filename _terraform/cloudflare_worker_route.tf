resource "cloudflare_workers_route" "static_files_worker" {
  zone_id     = cloudflare_zone.main.id
  pattern     = "https://${local.main_subdomain}/*"
  script_name = cloudflare_workers_script.static_files_worker.name
}

// I think you could do this with a URL Transform Rule,
// but terraform-provider-cloudflare as of 3.20.0
// does not support creating Transform Rules
resource "cloudflare_workers_route" "redirect_http_to_https_worker" {
  for_each    = toset(["", "*."])
  zone_id     = cloudflare_zone.main.id
  pattern     = "http://${each.key}${local.zone_name}/*"
  script_name = cloudflare_workers_script.redirect_http_to_https_worker.name
}

// I think you could do this with a URL Transform Rule,
// but terraform-provider-cloudflare as of 3.20.0
// does not support creating Transform Rules
resource "cloudflare_workers_route" "redirect_apex_to_blog" {
  for_each    = toset(["", "*."])
  zone_id     = cloudflare_zone.main.id
  pattern     = "https://${each.key}${local.zone_name}/*"
  script_name = cloudflare_workers_script.redirect_apex_to_blog.name
}
