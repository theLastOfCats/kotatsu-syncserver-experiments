defmodule Kotatsu.Config do
  @moduledoc "Environment configuration, validated fail-fast like the Go port."

  @enforce_keys [:dialect, :jwt_secret, :base_url, :allow_new_register, :port, :bind_host,
                 :database_path, :database_host, :database_port, :database_name,
                 :database_user, :database_password, :mail_provider, :smtp_host, :smtp_port,
                 :smtp_username, :smtp_password, :smtp_from, :api_per_second,
                 :auth_per_minute, :forgot_per_window, :reset_per_window, :password_concurrency]
  defstruct @enforce_keys

  defp env(name, fallback), do: System.get_env(name) || fallback |> to_string()

  defp positive(name, fallback) do
    raw = System.get_env(name)

    cond do
      raw == nil -> fallback
      true ->
        case Integer.parse(raw) do
          {n, ""} when n >= 1 -> n
          _ -> raise ArgumentError, "invalid #{name}"
        end
    end
  end

  defp parse_bool(raw) do
    case raw do
      v when v in ["1", "t", "T", "true", "TRUE", "True"] -> true
      v when v in ["0", "f", "F", "false", "FALSE", "False"] -> false
      _ -> raise ArgumentError, "ALLOW_NEW_REGISTER must be true or false"
    end
  end

  def load! do
    secret = System.get_env("JWT_SECRET") || raise(ArgumentError, "JWT_SECRET is required")
    if byte_size(secret) < 32, do: raise(ArgumentError, "JWT_SECRET must be at least 32 bytes")

    port = env("PORT", 8080) |> String.to_integer()
    base_url = env("BASE_URL", "http://localhost:#{port}")

    uri = URI.parse(base_url)

    unless uri.scheme in ["http", "https"] and uri.host not in [nil, ""] and uri.userinfo == nil do
      raise ArgumentError, "BASE_URL must be an absolute HTTP(S) URL"
    end

    mail_provider = env("MAIL_PROVIDER", "console") |> String.downcase()
    unless mail_provider in ["console", "smtp"], do: raise(ArgumentError, "MAIL_PROVIDER must be console or smtp")

    %__MODULE__{
      dialect: env("DATABASE_DIALECT", "sqlite") |> String.downcase(),
      jwt_secret: secret,
      base_url: String.trim_trailing(base_url, "/"),
      allow_new_register: parse_bool(env("ALLOW_NEW_REGISTER", "true")),
      port: port,
      bind_host: env("BIND_HOST", "127.0.0.1"),
      database_path: env("DATABASE_PATH", "kotatsu.db"),
      database_host: env("DATABASE_HOST", "127.0.0.1"),
      database_port: env("DATABASE_PORT", 3306) |> String.to_integer(),
      database_name: env("DATABASE_NAME", "kotatsu_db"),
      database_user: System.get_env("DATABASE_USER") || "",
      database_password: System.get_env("DATABASE_PASSWORD") || "",
      mail_provider: mail_provider,
      smtp_host: env("SMTP_HOST", "127.0.0.1"),
      smtp_port: env("SMTP_PORT", 1025) |> String.to_integer(),
      smtp_username: System.get_env("SMTP_USERNAME") || "",
      smtp_password: System.get_env("SMTP_PASSWORD") || "",
      smtp_from: env("SMTP_FROM", "kotatsu@localhost"),
      api_per_second: positive("RATE_LIMIT_API_PER_SECOND", 200),
      auth_per_minute: positive("RATE_LIMIT_AUTH_PER_MINUTE", 5),
      forgot_per_window: positive("RATE_LIMIT_FORGOT_PER_10_MINUTES", 5),
      reset_per_window: positive("RATE_LIMIT_RESET_PER_10_MINUTES", 5),
      password_concurrency: positive("RATE_LIMIT_PASSWORD_CONCURRENCY", 2)
    }
  end
end
