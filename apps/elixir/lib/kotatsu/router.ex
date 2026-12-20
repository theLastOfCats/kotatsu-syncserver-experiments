defmodule Kotatsu.Router do
  @moduledoc "Plug.Router mirroring the Go port's HTTP routes and handler semantics."

  use Plug.Router

  import Plug.Conn

  require Logger

  alias Kotatsu.{Auth, DB, Limiter, Manga, Sync, Wire}
  alias Kotatsu.Application, as: App

  @auth_body_limit 8192
  @sync_body_limit 67_108_864
  @compression_threshold 1024
  @i64_min -9_223_372_036_854_775_808
  @i64_max 9_223_372_036_854_775_807

  plug :normalize_path
  plug :fetch_query
  plug :api_limit
  plug :match
  plug :dispatch

  # ---------------- routes ----------------

  get "/" do
    handle_alive(conn)
  end

  head "/" do
    handle_alive(conn)
  end

  get "/deeplink/reset-password" do
    handle_reset_page(conn)
  end

  head "/deeplink/reset-password" do
    handle_reset_page(conn)
  end

  post "/auth" do
    cfg = App.config()
    throttled(conn, "auth:", 60_000, cfg.auth_per_minute, fn c -> handle_sign_in(c, cfg) end)
  end

  post "/forgot-password" do
    cfg = App.config()
    throttled(conn, "forgot:", 600_000, cfg.forgot_per_window, fn c -> handle_forgot(c, cfg) end)
  end

  post "/reset-password" do
    cfg = App.config()
    throttled(conn, "reset:", 600_000, cfg.reset_per_window, fn c -> handle_reset(c, cfg) end)
  end

  get "/me" do
    handle_profile(conn)
  end

  head "/me" do
    handle_profile(conn)
  end

  get "/manga" do
    handle_manga_list(conn)
  end

  head "/manga" do
    handle_manga_list(conn)
  end

  get "/manga/:id" do
    handle_manga_one(conn, id)
  end

  head "/manga/:id" do
    handle_manga_one(conn, id)
  end

  get "/resource/history" do
    handle_history_get(conn)
  end

  head "/resource/history" do
    handle_history_get(conn)
  end

  post "/resource/history" do
    handle_history_post(conn)
  end

  get "/resource/favourites" do
    handle_favourites_get(conn)
  end

  head "/resource/favourites" do
    handle_favourites_get(conn)
  end

  post "/resource/favourites" do
    handle_favourites_post(conn)
  end

  match _ do
    send_text(conn, 404, "Not Found")
  end

  # ---------------- plug chain ----------------

  defp normalize_path(conn, _opts) do
    conn =
      if String.starts_with?(conn.request_path, "//") do
        path = "/" <> String.trim_leading(conn.request_path, "/")
        %{conn | request_path: path, path_info: String.split(path, "/", trim: true)}
      else
        conn
      end

    put_resp_header(conn, "vary", "Accept-Encoding")
  end

  defp fetch_query(conn, _opts), do: Plug.Conn.fetch_query_params(conn)

  defp api_limit(conn, _opts) do
    if skip_api_limit?(conn) do
      conn
    else
      cfg = App.config()

      case Limiter.take("api", 1000, cfg.api_per_second) do
        0 -> conn
        wait -> conn |> reject_rate_limit(wait) |> halt()
      end
    end
  end

  defp skip_api_limit?(conn) do
    conn.method in ["GET", "HEAD"] and
      conn.request_path in ["/", "/deeplink/reset-password"]
  end

  # ---------------- plain handlers ----------------

  defp handle_alive(conn) do
    send_text(conn, 200, "Alive")
  end

  defp handle_reset_page(conn) do
    token = conn.query_params["token"]

    if is_binary(token) and String.trim(token) != "" do
      cfg = App.config()
      link = "kotatsu://reset-password?" <> URI.encode_query(base_url: cfg.base_url, token: token)
      js_link = Jason.encode!(link)
      html_link = html_escape(link)

      html =
        [
          "<!DOCTYPE html>",
          "<html lang=\"en\">",
          "<head>",
          "    <meta charset=\"UTF-8\">",
          "    <title>Reset password</title>",
          "    <style>",
          "        body {",
          "            font-family:-apple-system,'Segoe UI',Roboto,Arial,sans-serif;",
          "        }",
          "    </style>",
          "    <script type=\"text/javascript\">",
          "        window.location.href = #{js_link};",
          "    </script>",
          "</head>",
          "<body>",
          "<main>",
          "    <p>If you are not redirected automatically, <a href=\"#{html_link}\">click here</a>.</p>",
          "</main>",
          "</body>",
          "</html>"
        ]
        |> Enum.join("\n")

      conn
      |> put_resp_header("content-type", "text/html; charset=utf-8")
      |> send_resp(200, html)
    else
      send_text(conn, 400, "Missing token")
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  # ---------------- auth handlers ----------------

  defp handle_sign_in(conn, cfg) do
    case read_auth_json(conn) do
      {:error, conn} ->
        send_text(conn, 400, "Invalid JSON")

      {:ok, map, conn} ->
        try do
          case map do
            %{"email" => email, "password" => password}
            when is_binary(email) and is_binary(password) ->
              case Auth.sign_in(cfg, email, password) do
                {:ok, token} ->
                  send_json(conn, 200, Jason.encode!(%{"token" => token}))

                {:error, :busy} ->
                  send_busy(conn)

                {:error, status, message} ->
                  send_text(conn, status, message)
              end

            _ ->
              send_text(conn, 400, "Invalid JSON")
          end
        rescue
          e ->
            log_exception(e, __STACKTRACE__)
            send_text(conn, 500, "Internal server error")
        end
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp handle_forgot(conn, cfg) do
    case read_auth_json(conn) do
      {:error, conn} ->
        send_text(conn, 400, "Invalid JSON")

      {:ok, map, conn} ->
        try do
          case map do
            %{"email" => email} when is_binary(email) ->
              Auth.forgot(cfg, email)
              send_text(conn, 200, "A password reset email was sent")

            _ ->
              send_text(conn, 400, "Invalid JSON")
          end
        rescue
          e ->
            log_exception(e, __STACKTRACE__)
            send_text(conn, 500, "Internal server error")
        end
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp handle_reset(conn, cfg) do
    case read_auth_json(conn) do
      {:error, conn} ->
        send_text(conn, 400, "Invalid JSON")

      {:ok, map, conn} ->
        try do
          case map do
            %{"reset_token" => token, "password" => password}
            when is_binary(token) and is_binary(password) ->
              case Auth.reset(cfg, token, password) do
                :ok -> send_text(conn, 200, "Password has been reset successfully")
                {:error, :busy} -> send_busy(conn)
                {:error, status, message} -> send_text(conn, status, message)
              end

            _ ->
              send_text(conn, 400, "Invalid JSON")
          end
        rescue
          e ->
            log_exception(e, __STACKTRACE__)
            send_text(conn, 500, "Internal server error")
        end
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp handle_profile(conn) do
    cfg = App.config()

    case Auth.current_user_id(cfg, conn.req_headers) do
      :error ->
        send_resp(conn, 401, "")

      {:ok, id} ->
        case DB.query_one(DB.pool_name(), "SELECT email FROM users WHERE id = ?", [id]) do
          {:ok, [email]} ->
            send_json(conn, 200, Jason.encode!(%{"id" => id, "email" => email, "nickname" => nil}))

          _ ->
            send_text(conn, 500, "Internal server error")
        end
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  # ---------------- manga handlers ----------------

  defp handle_manga_list(conn) do
    offset = parse_nonneg_int(conn.query_params["offset"])
    limit = parse_nonneg_int(conn.query_params["limit"])

    case {offset, limit} do
      {{:ok, offset}, {:ok, limit}} ->
        rows = Manga.read_page(DB.pool_name(), offset, limit)
        body = "[" <> Enum.map_join(rows, ",", &Wire.manga_json/1) <> "]"
        send_json(conn, 200, body)

      _ ->
        send_text(conn, 400, "Invalid offset or limit")
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Database error")
  end

  defp handle_manga_one(conn, id_param) do
    case parse_int64(id_param) do
      {:ok, id} ->
        case Manga.read_one(DB.pool_name(), id) do
          {:ok, manga} ->
            [hydrated] = Manga.hydrate(DB.pool_name(), [manga])
            send_json(conn, 200, Wire.manga_json(hydrated))

          :error ->
            send_text(conn, 404, "Not Found")
        end

      :error ->
        send_text(conn, 404, "Not Found")
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Database error")
  end

  # ---------------- sync handlers ----------------

  defp handle_history_get(conn) do
    cfg = App.config()

    case Auth.current_user_id(cfg, conn.req_headers) do
      :error ->
        send_resp(conn, 401, "")

      {:ok, user} ->
        {rows, timestamp} = Sync.read_history(DB.pool_name(), user)
        send_json(conn, 200, Wire.history_package(rows, timestamp))
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp handle_history_post(conn) do
    cfg = App.config()

    case Auth.current_user_id(cfg, conn.req_headers) do
      :error ->
        send_resp(conn, 401, "")

      {:ok, user} ->
        case read_body_limited(conn, @sync_body_limit) do
          {:error, conn} ->
            send_text(conn, 400, "Invalid sync package")

          {:ok, body, conn} ->
            try do
              case decode_history_package(body) do
                {:error, :invalid} ->
                  send_text(conn, 400, "Invalid sync package")

                {:ok, input} ->
                  case run_history_transaction(cfg, user, input) do
                    {:ok, {rows, timestamp}} ->
                      if Sync.equal_history?(rows, input) do
                        send_resp(conn, 204, "")
                      else
                        send_json(conn, 200, Wire.history_package(rows, timestamp))
                      end

                    {:error, reason} ->
                      Logger.error("sync history transaction failed: #{inspect(reason)}")
                      send_text(conn, 500, "Internal server error")
                  end
              end
            rescue
              e ->
                log_exception(e, __STACKTRACE__)
                send_text(conn, 500, "Internal server error")
            end
        end
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp handle_favourites_get(conn) do
    cfg = App.config()

    case Auth.current_user_id(cfg, conn.req_headers) do
      :error ->
        send_resp(conn, 401, "")

      {:ok, user} ->
        {categories, favourites, timestamp} = Sync.read_favourites(DB.pool_name(), user)
        send_json(conn, 200, Wire.favourites_package(categories, favourites, timestamp))
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp handle_favourites_post(conn) do
    cfg = App.config()

    case Auth.current_user_id(cfg, conn.req_headers) do
      :error ->
        send_resp(conn, 401, "")

      {:ok, user} ->
        case read_body_limited(conn, @sync_body_limit) do
          {:error, conn} ->
            send_text(conn, 400, "Invalid sync package")

          {:ok, body, conn} ->
            try do
              case decode_favourites_package(body) do
                {:error, :invalid} ->
                  send_text(conn, 400, "Invalid sync package")

                {:ok, {categories, favourites}} ->
                  case run_favourites_transaction(cfg, user, categories, favourites) do
                    {:ok, {out_categories, out_favourites, timestamp}} ->
                      if Sync.equal_categories?(out_categories, categories) and
                           Sync.equal_favourites?(out_favourites, favourites) do
                        send_resp(conn, 204, "")
                      else
                        send_json(
                          conn,
                          200,
                          Wire.favourites_package(out_categories, out_favourites, timestamp)
                        )
                      end

                    {:error, reason} ->
                      Logger.error("sync favourites transaction failed: #{inspect(reason)}")
                      send_text(conn, 500, "Internal server error")
                  end
              end
            rescue
              _e in Sync.MissingCategory ->
                send_text(conn, 400, "favourite references a missing category")

              e ->
                log_exception(e, __STACKTRACE__)
                send_text(conn, 500, "Internal server error")
            end
        end
    end
  rescue
    e ->
      log_exception(e, __STACKTRACE__)
      send_text(conn, 500, "Internal server error")
  end

  defp run_history_transaction(cfg, user, input) do
    DB.transaction(fn tx ->
      Sync.lock_user(tx, cfg.dialect, user)
      Sync.merge_history(tx, cfg.dialect, user, input)
      {rows, timestamp} = Sync.read_history(tx, user)
      Sync.set_timestamp(tx, cfg.dialect, user, true)
      {rows, timestamp}
    end)
  end

  defp run_favourites_transaction(cfg, user, categories, favourites) do
    DB.transaction(fn tx ->
      Sync.lock_user(tx, cfg.dialect, user)
      Sync.merge_favourites(tx, cfg.dialect, user, categories, favourites)
      {out_categories, out_favourites, timestamp} = Sync.read_favourites(tx, user)
      Sync.set_timestamp(tx, cfg.dialect, user, false)
      {out_categories, out_favourites, timestamp}
    end)
  end

  # ---------------- decode helpers ----------------

  defp decode_history_package(body) do
    {:ok, Sync.decode_history(body)}
  rescue
    Sync.InvalidPackage -> {:error, :invalid}
  end

  defp decode_favourites_package(body) do
    {:ok, Sync.decode_favourites(body)}
  rescue
    Sync.InvalidPackage -> {:error, :invalid}
  end

  # ---------------- request helpers ----------------

  defp read_auth_json(conn) do
    case read_body_limited(conn, @auth_body_limit) do
      {:ok, body, conn} ->
        case Jason.decode(body) do
          {:ok, value} when is_map(value) -> {:ok, value, conn}
          _ -> {:error, conn}
        end

      {:error, conn} ->
        {:error, conn}
    end
  end

  defp read_body_limited(conn, max) do
    read_body_loop(conn, max, [], 0)
  end

  defp read_body_loop(conn, max, acc, size) do
    case read_body(conn, length: max - size + 1) do
      {:ok, chunk, conn} ->
        new_size = size + byte_size(chunk)

        if new_size > max do
          {:error, conn}
        else
          {:ok, IO.iodata_to_binary(Enum.reverse([chunk | acc])), conn}
        end

      {:more, chunk, conn} ->
        new_size = size + byte_size(chunk)

        if new_size > max or chunk == "" do
          {:error, conn}
        else
          read_body_loop(conn, max, [chunk | acc], new_size)
        end

      _ ->
        {:error, conn}
    end
  end

  defp throttled(conn, prefix, ttl_ms, limit, fun) do
    key = prefix <> ip_string(conn)

    case Limiter.take(key, ttl_ms, limit) do
      0 -> fun.(conn)
      wait -> conn |> reject_rate_limit(wait) |> halt()
    end
  end

  defp ip_string(conn) do
    conn.remote_ip |> :inet.ntoa() |> to_string()
  end

  # ---------------- response helpers ----------------

  defp send_text(conn, status, body) do
    conn
    |> put_resp_header("content-type", "text/plain; charset=utf-8")
    |> send_resp(status, body)
  end

  defp send_json(conn, status, body) do
    conn = put_resp_header(conn, "content-type", "application/json; charset=utf-8")

    if compress_json?(conn, status, body) do
      gzipped = :zlib.gzip(body)

      conn
      |> put_resp_header("content-encoding", "gzip")
      |> delete_resp_header("content-length")
      |> send_resp(status, gzipped)
    else
      send_resp(conn, status, body)
    end
  end

  defp send_busy(conn) do
    conn
    |> put_resp_header("retry-after", "1")
    |> send_text(503, "Password service is busy")
  end

  defp reject_rate_limit(conn, wait) do
    seconds = max(wait, 1)

    conn
    |> put_resp_header("retry-after", Integer.to_string(seconds))
    |> send_resp(429, "")
  end

  # ---------------- compression ----------------

  defp compress_json?(conn, status, body) do
    status >= 200 and status not in [204, 304] and
      byte_size(body) >= @compression_threshold and
      conn.method != "HEAD" and
      get_resp_header(conn, "content-encoding") == [] and
      accepts_gzip?(conn |> get_req_header("accept-encoding") |> List.first())
  end

  defp accepts_gzip?(header) when is_binary(header) do
    header
    |> String.split(",")
    |> Enum.reduce_while(false, fn part, wildcard ->
      [name | params] = String.split(part, ";")
      name = String.trim(name)

      if name != "gzip" and name != "*" do
        {:cont, wildcard}
      else
        quality =
          Enum.reduce(params, 1.0, fn field, quality ->
            case String.split(String.trim(field), "=", parts: 2) do
              [key, value] ->
                if String.downcase(String.trim(key)) == "q" do
                  case parse_float(String.trim(value)) do
                    {:ok, q} when q >= 0.0 and q <= 1.0 -> q
                    _ -> 0.0
                  end
                else
                  quality
                end

              _ ->
                quality
            end
          end)

        if name == "gzip" do
          {:halt, quality > 0.0}
        else
          {:cont, quality > 0.0}
        end
      end
    end)
  end

  defp accepts_gzip?(_), do: false

  defp parse_float(value) do
    case Float.parse(value) do
      {q, ""} ->
        {:ok, q}

      _ ->
        case Integer.parse(value) do
          {q, ""} -> {:ok, q * 1.0}
          _ -> :error
        end
    end
  end

  # ---------------- misc helpers ----------------

  defp parse_nonneg_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 0 and n <= @i64_max -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_nonneg_int(_), do: :error

  defp parse_int64(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= @i64_min and n <= @i64_max -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_int64(_), do: :error

  defp html_escape(value) do
    value
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&#39;")
  end

  defp log_exception(exception, stacktrace) do
    Logger.error(Exception.format(:error, exception, stacktrace))
  end
end
