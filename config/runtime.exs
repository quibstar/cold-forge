import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/cold_forge start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
# Outside production, read `secrets/.env` into the environment so a key kept in
# that file is picked up by a plain `mix` or `iex -S mix` without remembering to
# source it. Production gets its variables from the host, so this is skipped
# there — and it never overwrites a variable that is already set, so an
# explicit export still wins.
if config_env() != :prod do
  env_file = Path.expand("../secrets/.env", __DIR__)

  if File.exists?(env_file) do
    env_file
    |> File.read!()
    |> String.split(["\n", "\r\n"], trim: true)
    |> Enum.reject(&(String.starts_with?(String.trim(&1), "#") or String.trim(&1) == ""))
    |> Enum.each(fn line ->
      case String.split(line, "=", parts: 2) do
        [name, value] ->
          name = name |> String.trim() |> String.replace_prefix("export ", "") |> String.trim()

          value =
            value
            |> String.trim()
            |> String.trim(~s("))
            |> String.trim("'")

          if name != "" and System.get_env(name) in [nil, ""] do
            System.put_env(name, value)
          end

        _ ->
          :ok
      end
    end)
  end
end

# Google Places, for discovering organisations to prospect. Same shape as
# exterior_ops_hq: absent key, absent config, and `Sourcing` reports that
# rather than calling with an empty key.
if google_places_key = System.get_env("GOOGLE_PLACES_API_KEY") do
  config :cold_forge, google_places_api_key: google_places_key
end

# Reoon Email Verifier, for checking an address before it's sent to. Without
# it the contact finder records addresses unchecked, as before.
# Claude, for writing personal opening lines (`ColdForge.Openers`). Without a
# key nothing is written and every email goes out as it is.
if anthropic_key = System.get_env("ANTHROPIC_API_KEY") do
  config :cold_forge, anthropic_api_key: anthropic_key
end

if opener_model = System.get_env("OPENER_MODEL") do
  config :cold_forge, opener_model: opener_model
end

# The model that reads an owner's name off a website when the free patterns
# find nothing. Defaults to claude-haiku-5-5 (ColdForge.Owners.Claude).
if owner_model = System.get_env("OWNER_MODEL") do
  config :cold_forge, owner_model: owner_model
end

if reoon_key = System.get_env("REOON_API_KEY") do
  config :cold_forge, reoon_api_key: reoon_key
end

if System.get_env("PHX_SERVER") do
  config :cold_forge, ColdForgeWeb.Endpoint, server: true
end

config :cold_forge, ColdForgeWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :cold_forge, ColdForge.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  config :cold_forge, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :cold_forge, ColdForgeWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :cold_forge, ColdForgeWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :cold_forge, ColdForgeWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # Uploaded logos live on a mounted volume, not inside the release — see
  # `ColdForge.Uploads` for why `priv` cannot hold them.
  # Where magic-link and confirmation mail comes from. Defaults to the sending
  # host, which is a verified SES domain, so any local part on it is accepted.
  config :cold_forge,
         :operator_from_email,
         System.get_env("OPERATOR_FROM_EMAIL") || "no-reply@#{host}"

  config :cold_forge, :uploads_dir, System.get_env("UPLOADS_DIR") || "/app/uploads"

  # The shared secret in the inbound webhook's URL, where replies arrive.
  # Optional rather than `fetch_env!`: the endpoint already refuses everything
  # without it, so a deploy that hasn't set up inbound mail yet should still
  # boot and send. What it must never do is accept mail from whoever finds the
  # path, and it doesn't.
  config :cold_forge, :inbound_token, System.get_env("INBOUND_TOKEN")

  # Instagram logins, one per project slug. Without them nothing is posted.
  config :cold_forge,
         :instagram_logins,
         ColdForge.Social.Instagram.parse_logins(System.get_env("SOCIAL_INSTAGRAM"))

  # ## Mailer — Amazon SES
  #
  # SES is the adapter here because it tolerates cold outreach as long as your
  # bounce and complaint rates stay low. Most transactional providers
  # (Postmark, Resend, SendGrid) prohibit it outright in their acceptable-use
  # policy, so a working integration there is still an account waiting to be
  # closed.
  #
  # The IAM user needs `ses:SendRawEmail`, and every project's from-address has
  # to be a verified identity (or sit under a verified domain) in the same
  # region. New accounts are in the SES sandbox and can only mail verified
  # addresses — request production access before a real send.
  config :cold_forge, ColdForge.Mailer,
    adapter: Swoosh.Adapters.AmazonSES,
    region: System.get_env("AWS_SES_REGION") || "us-east-1",
    access_key: System.fetch_env!("AWS_ACCESS_KEY_ID"),
    secret: System.fetch_env!("AWS_SECRET_ACCESS_KEY")
end
