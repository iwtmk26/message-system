# Teams への通知方式。"email"（今までどおり SES）か "webhook"（Teams Workflows の Webhook、メンション付き）。
# Webhook の URL を Secrets Manager に登録し、テスト環境で確かめてから "webhook" にする。
variable "notify_mode" {
  type    = string
  default = "email"

  validation {
    condition     = contains(["email", "webhook"], var.notify_mode)
    error_message = "notify_mode は email か webhook。"
  }
}
