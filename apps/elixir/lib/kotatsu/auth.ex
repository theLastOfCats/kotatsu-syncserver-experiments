defmodule Kotatsu.Auth do
  @moduledoc "Accounts, Argon2id password hashing, HS256 JWT sessions, password reset."

  alias Kotatsu.{Config, DB, Mailer, PasswordGate}

  @issuer "http://0.0.0.0:8080/"
  @audience "http://0.0.0.0:8080/resource"
  @password_message "Password should be from 2 to 24 characters long"

  # ---------- helpers ----------

  def utf16_length(s) do
    s
    |> :unicode.characters_to_binary(:utf8, :utf16)
    |> byte_size()
    |> div(2)
  end

  def valid_password(pw) do
    n = utf16_length(pw)
    n >= 2 and n <= 24
  end

  def password_message, do: @password_message

  defp with_password_gate(fun) do
    if PasswordGate.acquire() do
      try do
        {:ok, fun.()}
      after
        PasswordGate.release()
      end
    else
      :busy
    end
  end

  # Argon2id profile pinned like Go/C#/Crystal: m=65536,t=3,p=4, 16B salt, 32B digest, v=19.
  def new_hash(pw) do
    # argon2_elixir's m_cost is log2(KiB): 16 == 65536 KiB, matching Go's m=65536.
    Argon2.hash_pwd_salt(pw, t_cost: 3, m_cost: 16, parallelism: 4, salt_len: 16, hashlen: 32)
  end

  def matches_hash(pw, encoded) when is_binary(encoded) do
    case String.split(encoded, "$") do
      ["", "argon2id", "v=19", "m=65536,t=3,p=4", salt_b64, hash_b64] ->
        with {:ok, salt} <- Base.decode64(salt_b64, padding: false),
             {:ok, hash} <- Base.decode64(hash_b64, padding: false),
             true <- byte_size(salt) == 16 and byte_size(hash) == 32 do
          Argon2.verify_pass(pw, encoded)
        else
          _ -> false
        end

      _ ->
        false
    end
  rescue
    _ -> false
  end

  def matches_hash(_, _), do: false

  # ---------- JWT (HS256, hand-rolled like the C# port) ----------

  defp b64url(data), do: Base.url_encode64(data, padding: false)

  defp b64url_decode(s) do
    case Base.url_decode64(s, padding: false) do
      {:ok, v} -> {:ok, v}
      _ -> :error
    end
  end

  defp hmac(secret, data), do: :crypto.mac(:hmac, :sha256, secret, data)

  def sign_token(%Config{} = cfg, user_id, version) do
    header = Jason.encode!(%{"alg" => "HS256", "typ" => "JWT"})

    claims =
      Jason.encode!(%{
        "iss" => @issuer,
        "aud" => @audience,
        "exp" => System.os_time(:second) + 30 * 24 * 60 * 60,
        "user_id" => user_id,
        "version" => version
      })

    signed = b64url(header) <> "." <> b64url(claims)
    signed <> "." <> b64url(hmac(cfg.jwt_secret, signed))
  end

  defp constant_time_equal?(a, b) when byte_size(a) == byte_size(b) do
    :crypto.hash_equals(a, b)
  rescue
    _ -> slow_equal(a, b)
  end

  defp constant_time_equal?(_, _), do: false

  defp slow_equal(a, b) do
    import Bitwise

    diff =
      Enum.zip(:binary.bin_to_list(a), :binary.bin_to_list(b))
      |> Enum.reduce(0, fn {x, y}, acc -> bor(acc, bxor(x, y)) end)

    diff == 0
  end

  # Returns {:ok, user_id} | :error. Checks signature before parsing claims.
  def verify_token(%Config{} = cfg, token) when is_binary(token) do
    with [header_b64, claims_b64, sig_b64] <- String.split(token, "."),
         {:ok, sig} <- b64url_decode(sig_b64),
         true <- constant_time_equal?(sig, hmac(cfg.jwt_secret, header_b64 <> "." <> claims_b64)),
         {:ok, header_json} <- b64url_decode(header_b64),
         {:ok, header} <- Jason.decode(header_json),
         true <- header["alg"] == "HS256",
         {:ok, claims_json} <- b64url_decode(claims_b64),
         {:ok, claims} <- Jason.decode(claims_json),
         true <- claims["iss"] == @issuer,
         true <- aud_ok?(claims["aud"]),
         true <- is_integer(claims["exp"]) and claims["exp"] > System.os_time(:second),
         true <- is_integer(claims["user_id"]) and claims["user_id"] > 0 do
      {:ok, claims}
    else
      _ -> :error
    end
  end

  def verify_token(_, _), do: :error

  defp aud_ok?(aud) when is_binary(aud), do: aud == @audience
  defp aud_ok?(aud) when is_list(aud), do: @audience in aud
  defp aud_ok?(_), do: false

  def current_user_id(%Config{} = cfg, headers) do
    auth = headers |> Enum.find_value(fn {k, v} -> if String.downcase(k) == "authorization", do: v end)

    with auth when is_binary(auth) <- auth,
         "Bearer " <> token <- auth,
         {:ok, claims} <- verify_token(cfg, token) do
      case DB.query_one(DB.pool_name(), "SELECT session_version FROM users WHERE id = ?", [claims["user_id"]]) do
        {:ok, [version]} -> if version == claims["version"], do: {:ok, claims["user_id"]}, else: :error
        _ -> :error
      end
    else
      _ -> :error
    end
  end

  # ---------- flows ----------

  # {:ok, token} | {:error, :busy} | {:error, status, message}
  def sign_in(%Config{} = cfg, email, password) do
    cond do
      not valid_password(password) ->
        {:error, 400, "400: java.lang.IllegalArgumentException: " <> @password_message}

      utf16_length(email) < 5 or utf16_length(email) > 320 or not String.contains?(email, "@") or
          String.contains?(email, ["\r", "\n"]) ->
        {:error, 400, "400: java.lang.IllegalArgumentException: Invalid email address"}

      true ->
        do_sign_in(cfg, email, password)
    end
  end

  defp lookup(email) do
    case DB.query_one(DB.pool_name(), "SELECT id, password_hash, session_version FROM users WHERE email = ?", [email]) do
      {:ok, [id, hash, version]} -> {:ok, id, hash, version}
      _ -> :error
    end
  end

  defp do_sign_in(cfg, email, password) do
    case lookup(email) do
      {:ok, id, hash, version} -> verify_and_issue(cfg, password, id, hash, version, false)
      :error ->
        if cfg.allow_new_register do
          case with_password_gate(fn -> new_hash(password) end) do
            :busy -> {:error, :busy}
            {:ok, password_hash} -> insert_user(cfg, email, password, password_hash)
          end
        else
          {:error, 400, "Wrong password"}
        end
    end
  rescue
    _ -> {:error, 500, "Internal server error"}
  end

  defp insert_user(cfg, email, password, password_hash) do
    result = DB.query_one(DB.pool_name(), "INSERT INTO users (email, password_hash) VALUES (?, ?)", [email, password_hash])

    id =
      case result do
        {:ok, _} -> DB.scalar(DB.pool_name(), "SELECT id FROM users WHERE email = ?", [email])
        _ -> nil
      end

    cond do
      is_integer(id) ->
        {:ok, sign_token(cfg, id, 0)}

      true ->
        case lookup(email) do
          {:ok, uid, hash, version} -> verify_and_issue(cfg, password, uid, hash, version, false)
          :error -> {:error, 500, "Internal server error"}
        end
    end
  rescue
    _ ->
      case lookup(email) do
        {:ok, uid, hash, version} -> verify_and_issue(cfg, password, uid, hash, version, false)
        :error -> {:error, 500, "Internal server error"}
      end
  end

  defp verify_and_issue(cfg, password, id, hash, version, _created) do
    case with_password_gate(fn -> matches_hash(password, hash) end) do
      :busy ->
        {:error, :busy}

      {:ok, true} ->
        {:ok, sign_token(cfg, id, version)}

      {:ok, false} ->
        {:error, 400, "Wrong password"}
    end
  end

  def reset_digest(token), do: :crypto.hash(:sha256, token) |> Base.encode16(case: :lower)

  # Always :ok to the caller (opaque 200); delivery failure clears the token.
  def forgot(%Config{} = cfg, email) do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    digest = reset_digest(token)
    now = System.os_time(:second)

    try do
      res =
        DB.query!(DB.pool_name(),
          "UPDATE users SET reset_hash = ?, reset_expires = ? WHERE email = ? AND (reset_hash IS NULL OR reset_expires <= ?)",
          [digest, now + 900, email, now])

      if res.num_rows == 1 do
        link = cfg.base_url <> "/deeplink/reset-password?token=" <> URI.encode_www_form(token)

        case Mailer.send_reset(cfg, email, link) do
          :ok ->
            :ok

          _ ->
            DB.query!(DB.pool_name(), "UPDATE users SET reset_hash = NULL, reset_expires = NULL WHERE reset_hash = ?", [digest])
            :ok
        end
      else
        :ok
      end
    rescue
      _ -> :ok
    end
  end

  def reset(%Config{} = cfg, token, password) do
    digest = reset_digest(token)
    now = System.os_time(:second)

    with {:ok, [id]} <- DB.query_one(DB.pool_name(), "SELECT id FROM users WHERE reset_hash = ? AND reset_expires > ?", [digest, now]),
         true <- valid_password(password) do
      case with_password_gate(fn -> new_hash(password) end) do
        :busy ->
          {:error, :busy}

        {:ok, password_hash} ->
          res =
            DB.query!(DB.pool_name(),
              "UPDATE users SET password_hash = ?, session_version = session_version + 1, reset_hash = NULL, reset_expires = NULL WHERE id = ? AND reset_hash = ? AND reset_expires > ?",
              [password_hash, id, digest, now])

          if res.num_rows == 1, do: :ok, else: {:error, 400, "Invalid or expired token"}
      end
    else
      {:ok, _} -> {:error, 400, "Password should be from 2 to 24 characters long"}
      _ -> {:error, 400, "Invalid or expired token"}
    end
  rescue
    _ -> {:error, 500, "Internal server error"}
  end
end
