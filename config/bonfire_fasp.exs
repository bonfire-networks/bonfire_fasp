import Config

#### Extension-specific compile-time configuration goes here, everything else should be in `Bonfire.Fasp.RuntimeConfig`

config :fasp_ex,
  adapter: Bonfire.Fasp.Adapter,
  # nil: the adapter of `config :tesla, :adapter`, the one `Bonfire.Common.HTTP` uses (Finch, or `Tesla.Mock` in tests)
  tesla_adapter: nil,
  # the same telemetry and SSRF protection as `Bonfire.Common.HTTP.Connection`: FASP base URLs come from admins and remote servers
  tesla_middleware: [Tesla.Middleware.Telemetry, Bonfire.Common.HTTP.SSRF]

config :bonfire_fasp,
  # who may register with us as their FASP, once the provider is enabled (an instance setting, so an admin can change it): `:allowlist` (servers in the instance-wide allow-list), `:open` (anyone) or `:closed` (nobody)
  provider_registration: :allowlist
