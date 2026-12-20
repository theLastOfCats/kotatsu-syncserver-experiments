defmodule Kotatsu.DB do
  @moduledoc "Database pool + schema. Tables mirror the Go port exactly."

  alias Kotatsu.Config

  def pool_name, do: Kotatsu.Pool

  def child_spec(%Config{} = cfg) do
    case cfg.dialect do
      "sqlite" ->
        opts =
          Keyword.merge(
            [
              database: Path.expand(cfg.database_path),
              journal_mode: :wal,
              synchronous: :full,
              foreign_keys: :on,
              busy_timeout: 10_000
            ],
            name: pool_name(),
            # One connection serializes every request behind any open
            # transaction; DBConnection then drops queued checkouts
            # (HTTP 500 under concurrent load). WAL + busy_timeout make
            # a small pool safe: SQLite itself serializes writers.
            pool_size: 10,
            queue_target: 30_000
          )

        %{id: __MODULE__, start: {DBConnection, :start_link, [Exqlite.Connection, opts]}}

      "mysql" ->
        # MyXQL.child_spec injects required defaults (disconnect_on_error_codes).
        opts =
          Keyword.merge(
            [
              hostname: cfg.database_host,
              port: cfg.database_port,
              username: cfg.database_user,
              password: cfg.database_password,
              # caching_sha2_password full auth needs TLS or RSA exchange;
              # MySQL servers offer TLS by default, encrypt if available.
              ssl: [verify: :verify_none],
              database: cfg.database_name
            ],
            name: pool_name(),
            pool_size: 10,
            queue_target: 30_000
          )

        %{MyXQL.child_spec(opts) | id: __MODULE__}

      other ->
        raise ArgumentError, "DATABASE_DIALECT must be sqlite or mysql, got: #{other}"
    end
  end

  # Run a query on a connection (pool member or transaction conn).
  def query!(conn, sql, params \\ []) do
    query =
      case Application.get_env(:kotatsu, :config).dialect do
        "sqlite" -> %Exqlite.Query{statement: sql}
        # Unnamed MyXQL queries are never cached: every statement costs
        # COM_STMT_PREPARE + EXECUTE + CLOSE. Naming by the statement
        # text lets MyXQL reuse the prepared statement per connection.
        _ -> %MyXQL.Query{name: sql, cache: :statement, statement: sql}
      end

    # Exqlite reports num_rows as rows returned (0 for UPDATE/DELETE);
    # changes() on the same connection gives the affected-row count
    # MyXQL already reports. Callers gate on num_rows like the Go port.
    # changes() is per-connection state: with a pool larger than one,
    # the follow-up SELECT may land on a different connection and
    # report 0. When called on the pool itself, run the statement and
    # SELECT changes() inside one transaction so they share the
    # checked-out connection.
    # Only writes need the transaction wrap (for changes() affinity);
    # SELECTs go straight to the pool so WAL reads stay parallel and
    # never queue behind a writer's BEGIN IMMEDIATE lock.
    if is_atom(conn) and match?(%Exqlite.Query{}, query) and write_statement?(sql) do
      {:ok, result} =
        DBConnection.transaction(conn, fn tx ->
          {_q, res} = DBConnection.prepare_execute!(tx, query, params)
          fix_num_rows(tx, res)
        end, mode: :immediate)

      result
    else
      {_q, result} = DBConnection.prepare_execute!(conn, query, params)
      fix_num_rows(conn, result)
    end
  end

  defp write_statement?(sql) do
    head = sql |> String.trim_leading() |> String.upcase()
    Enum.any?(["INSERT", "UPDATE", "DELETE", "REPLACE"], &String.starts_with?(head, &1))
  end

  defp fix_num_rows(conn, result) do
    if match?(%Exqlite.Result{columns: []}, result) do
      {_q, changes} =
        DBConnection.prepare_execute!(conn, %Exqlite.Query{statement: "SELECT changes()"}, [])

      %{result | num_rows: changes.rows |> hd() |> hd()}
    else
      result
    end
  end

  def query_one(conn, sql, params \\ []) do
    case query!(conn, sql, params).rows do
      [row | _] -> {:ok, row}
      _ -> :error
    end
  end

  def scalar(conn, sql, params \\ []) do
    case query!(conn, sql, params).rows do
      [[v] | _] -> v
      _ -> nil
    end
  end

  def exec!(conn, sql, params \\ []) do
    query!(conn, sql, params)
  end

  # SQLite: BEGIN IMMEDIATE takes the write lock up front (busy_timeout
  # applies) instead of failing mid-transaction with SQLITE_BUSY when a
  # deferred read transaction upgrades under concurrent writers.
  def transaction(fun) do
    # timeout: a 200-entry merge legitimately holds the connection
    # longer than DBConnection's 15s holder default; without this the
    # pool kills the transaction mid-loop (HTTP 500 under load).
    opts =
      if Application.get_env(:kotatsu, :config).dialect == "sqlite",
        do: [mode: :immediate, timeout: 120_000],
        else: [timeout: 120_000]

    DBConnection.transaction(pool_name(), fun, opts)
  end

  def migrate!(%Config{} = cfg) do
    identity = if cfg.dialect == "mysql", do: "BIGINT PRIMARY KEY AUTO_INCREMENT", else: "INTEGER PRIMARY KEY"
    text = if cfg.dialect == "mysql", do: "LONGTEXT", else: "TEXT"

    statements = [
      "CREATE TABLE IF NOT EXISTS users (id #{identity}, email VARCHAR(320) NOT NULL UNIQUE, password_hash VARCHAR(160) NOT NULL, session_version BIGINT NOT NULL DEFAULT 0, reset_hash CHAR(64) UNIQUE, reset_expires BIGINT)",
      "CREATE TABLE IF NOT EXISTS catalog_manga (id BIGINT PRIMARY KEY, payload #{text} NOT NULL)",
      "CREATE TABLE IF NOT EXISTS catalog_tags (id BIGINT PRIMARY KEY, payload #{text} NOT NULL)",
      "CREATE TABLE IF NOT EXISTS catalog_manga_tags (manga_id BIGINT NOT NULL, tag_id BIGINT NOT NULL, PRIMARY KEY (manga_id, tag_id))",
      "CREATE TABLE IF NOT EXISTS sync_state (user_id BIGINT PRIMARY KEY, history_at BIGINT NOT NULL, favourites_at BIGINT NOT NULL)",
      "CREATE TABLE IF NOT EXISTS sync_history (user_id BIGINT NOT NULL, manga_id BIGINT NOT NULL, created_at BIGINT NOT NULL, updated_at BIGINT NOT NULL, chapter_id BIGINT NOT NULL, page INTEGER NOT NULL, scroll FLOAT NOT NULL, percent FLOAT NOT NULL, chapters INTEGER NOT NULL, deleted_at BIGINT NOT NULL, PRIMARY KEY (user_id, manga_id))",
      "CREATE TABLE IF NOT EXISTS sync_categories (user_id BIGINT NOT NULL, category_id BIGINT NOT NULL, created_at BIGINT NOT NULL, sort_key INTEGER NOT NULL, track INTEGER NOT NULL, title VARCHAR(120) NOT NULL, sort_order VARCHAR(255) NOT NULL, deleted_at BIGINT NOT NULL, show_in_lib INTEGER NOT NULL, PRIMARY KEY (user_id, category_id))",
      "CREATE TABLE IF NOT EXISTS sync_favourites (user_id BIGINT NOT NULL, manga_id BIGINT NOT NULL, category_id BIGINT NOT NULL, sort_key INTEGER NOT NULL, pinned INTEGER NOT NULL, created_at BIGINT NOT NULL, deleted_at BIGINT NOT NULL, PRIMARY KEY (user_id, manga_id, category_id))"
    ]

    DBConnection.transaction(pool_name(), fn conn ->
      Enum.each(statements, &query!(conn, &1))
    end)
  end
end
