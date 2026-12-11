variable "subscription_id" {
  type        = string
  description = "Subscription that owns datenkrake-rg. Not the one that owns the shared Grafana instance's role assignments."
}

variable "operator_ip_cidr" {
  type        = string
  description = "IPv4 of the instructor in CIDR form. curl -4 -s https://ifconfig.me ; append /32"
}

variable "amg_outbound_cidrs" {
  type        = string
  default     = "*"
  description = "'*' until deterministic outbound IP is enabled on the shared instance, otherwise the AMG egress range as one CIDR."

  # A string, not a list: the value is inlined into an NSG rule, and Azure rejects '*'
  # and service tags in the plural source_address_prefixes of an inline rule (see
  # network.tf). Widen to a supernet rather than adding entries.
}

variable "student_group_object_id" {
  type        = string
  description = "Entra group object id that receives Grafana Viewer on the shared instance."
}

variable "ssh_public_key" {
  type        = string
  description = "Public key installed for user datenkrake on all three VMs."
}

variable "alert_email" {
  type        = string
  description = "Address the action group mails and the budget notifies."
}
