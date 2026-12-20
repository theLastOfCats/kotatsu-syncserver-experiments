defmodule Kotatsu.Sync do
  @moduledoc "History/favourites sync: strict decode, merge arbitration, readback. Mirrors the Go port."

  alias Kotatsu.{DB, Manga, Wire}

  defmodule InvalidPackage do
    defexception [:message]
  end

  defmodule MissingCategory do
    defexception [:message]
  end

  @i64_min -9_223_372_036_854_775_808
  @i64_max 9_223_372_036_854_775_807

  # ---------------- decode ----------------

  defp bad, do: raise(InvalidPackage, message: "Invalid sync package")

  defp req_nonnull(map, fields) do
    Enum.each(fields, fn f ->
      unless is_map(map) and Map.has_key?(map, f) and not is_nil(map[f]), do: bad()
    end)
  end

  defp req_present(map, fields) do
    Enum.each(fields, fn f ->
      unless is_map(map) and Map.has_key?(map, f), do: bad()
    end)
  end

  defp int_val(map, f) do
    v = map[f]
    unless is_integer(v) and v >= @i64_min and v <= @i64_max, do: bad()
    v
  end

  defp float_val(map, f) do
    v = map[f]
    unless (is_integer(v) or is_float(v)) and Wire.finite_number?(v), do: bad()
    Wire.f32(v)
  end

  defp bool_val(map, f) do
    v = map[f]
    unless is_boolean(v), do: bad()
    v
  end

  defp string_val(map, f) do
    v = map[f]
    unless is_binary(v), do: bad()
    v
  end

  defp validate_manga(m) do
    unless is_map(m), do: bad()
    req_nonnull(m, ["manga_id", "title", "url", "public_url", "rating", "cover_url", "tags", "source"])
    req_present(m, ["alt_title", "large_cover_url", "state", "author"])
    if Map.has_key?(m, "nsfw") and is_nil(m["nsfw"]), do: bad()
    unless is_integer(m["manga_id"]), do: bad()
    unless is_binary(m["title"]) and is_binary(m["url"]) and is_binary(m["public_url"]) and is_binary(m["cover_url"]) and is_binary(m["source"]), do: bad()
    unless (is_integer(m["rating"]) or is_float(m["rating"])) and Wire.finite_number?(m["rating"]), do: bad()
    for f <- ["alt_title", "large_cover_url", "state", "author"] do
      unless is_nil(m[f]) or is_binary(m[f]), do: bad()
    end
    unless is_nil(m["content_rating"]) or is_binary(m["content_rating"]), do: bad()
    if Map.has_key?(m, "nsfw") and not is_boolean(m["nsfw"]), do: bad()
    unless is_list(m["tags"]), do: bad()

    Enum.each(m["tags"], fn tag ->
      unless is_map(tag), do: bad()
      req_nonnull(tag, ["tag_id", "title", "key", "source"])
      unless is_integer(tag["tag_id"]) and is_binary(tag["title"]) and is_binary(tag["key"]) and is_binary(tag["source"]), do: bad()
      if Map.has_key?(tag, "pinned") and not is_boolean(tag["pinned"]), do: bad()
    end)

    # Normalized stored form (float32 rating, defaults filled), tags as sent.
    %{
      "manga_id" => m["manga_id"],
      "title" => m["title"],
      "alt_title" => m["alt_title"],
      "url" => m["url"],
      "public_url" => m["public_url"],
      "rating" => Wire.f32(m["rating"]),
      "content_rating" => Map.get(m, "content_rating"),
      "cover_url" => m["cover_url"],
      "large_cover_url" => m["large_cover_url"],
      "tags" => Enum.map(m["tags"], fn t -> %{"tag_id" => t["tag_id"], "title" => t["title"], "key" => t["key"], "source" => t["source"], "pinned" => Map.get(t, "pinned", false)} end),
      "state" => m["state"],
      "author" => m["author"],
      "source" => m["source"],
      "nsfw" => Map.get(m, "nsfw", false)
    }
  end

  defp parse_top(body) do
    case Jason.decode(body) do
      {:ok, top} when is_map(top) ->
        req_present(top, ["timestamp"])
        ts = top["timestamp"]
        unless is_nil(ts) or (is_integer(ts) and ts >= @i64_min and ts <= @i64_max), do: bad()
        top

      _ ->
        bad()
    end
  end

  def decode_history(body) do
    top = parse_top(body)
    rows = top["history"]
    unless is_list(rows), do: bad()

    Enum.map(rows, fn r ->
      unless is_map(r), do: bad()
      req_nonnull(r, ["manga_id", "manga", "created_at", "updated_at", "chapter_id", "page", "scroll", "percent", "deleted_at"])
      if Map.has_key?(r, "chapters") and is_nil(r["chapters"]), do: bad()
      manga = validate_manga(r["manga"])
      manga_id = int_val(r, "manga_id")
      unless manga_id == manga["manga_id"], do: bad()

      chapters = if Map.has_key?(r, "chapters"), do: int_val(r, "chapters"), else: -1

      %{
        "manga_id" => manga_id,
        "manga" => manga,
        "created_at" => int_val(r, "created_at"),
        "updated_at" => int_val(r, "updated_at"),
        "chapter_id" => int_val(r, "chapter_id"),
        "page" => int_val(r, "page"),
        "scroll" => float_val(r, "scroll"),
        "percent" => float_val(r, "percent"),
        "chapters" => chapters,
        "deleted_at" => int_val(r, "deleted_at")
      }
    end)
  end

  def decode_favourites(body) do
    top = parse_top(body)
    cats = top["categories"]
    favs = top["favourites"]
    unless is_list(cats) and is_list(favs), do: bad()

    categories =
      Enum.map(cats, fn c ->
        unless is_map(c), do: bad()
        req_nonnull(c, ["category_id", "created_at", "sort_key", "track", "title", "order", "deleted_at", "show_in_lib"])

        %{
          "category_id" => int_val(c, "category_id"),
          "created_at" => int_val(c, "created_at"),
          "sort_key" => int_val(c, "sort_key"),
          "track" => bool_val(c, "track"),
          "title" => string_val(c, "title"),
          "order" => string_val(c, "order"),
          "deleted_at" => int_val(c, "deleted_at"),
          "show_in_lib" => bool_val(c, "show_in_lib")
        }
      end)

    favourites =
      Enum.map(favs, fn f ->
        unless is_map(f), do: bad()
        req_nonnull(f, ["manga_id", "manga", "category_id", "sort_key", "pinned", "created_at", "deleted_at"])
        manga = validate_manga(f["manga"])
        manga_id = int_val(f, "manga_id")
        unless manga_id == manga["manga_id"], do: bad()

        %{
          "manga_id" => manga_id,
          "manga" => manga,
          "category_id" => int_val(f, "category_id"),
          "sort_key" => int_val(f, "sort_key"),
          "pinned" => bool_val(f, "pinned"),
          "created_at" => int_val(f, "created_at"),
          "deleted_at" => int_val(f, "deleted_at")
        }
      end)

    {categories, favourites}
  end

  # ---------------- arbitration ----------------

  # Two tombstones must not move a deletion backwards; both-live always accepts;
  # mixed state: later event wins, tombstone wins ties. Same as Go acceptLibraryRow.
  def accept_library_row(old_created, old_deleted, new_created, new_deleted) do
    cond do
      old_deleted != 0 and new_deleted != 0 ->
        new_deleted >= old_deleted

      (old_deleted == 0) == (new_deleted == 0) ->
        true

      true ->
        old_event = max(old_created, old_deleted)
        new_event = max(new_created, new_deleted)
        if old_event == new_event, do: new_deleted != 0, else: new_event > old_event
    end
  end

  defp history_accept?(clock, row) do
    cond do
      not clock.exists -> true
      row["updated_at"] < clock.at -> false
      row["updated_at"] == clock.at and clock.deleted != 0 and (row["deleted_at"] == 0 or row["deleted_at"] < clock.deleted) -> false
      clock.deleted != 0 and row["deleted_at"] == 0 and row["updated_at"] <= clock.deleted -> false
      true -> true
    end
  end

  # ---------------- storage helpers ----------------

  def lock_user(conn, dialect, user) do
    sql = if dialect == "mysql", do: "SELECT id FROM users WHERE id = ? FOR UPDATE", else: "SELECT id FROM users WHERE id = ?"
    case DB.query_one(conn, sql, [user]) do
      {:ok, _} -> :ok
      _ -> raise "sync account missing"
    end
  end

  defp sync_ts(conn, user, column) do
    # column is a fixed internal name, never user input.
    case DB.query_one(conn, "SELECT #{column} FROM sync_state WHERE user_id = ?", [user]) do
      {:ok, [v]} -> v
      _ -> 0
    end
  end

  def set_timestamp(conn, dialect, user, history?) do
    now = System.os_time(:millisecond)

    {sql, params} =
      if dialect == "mysql" do
        if history? do
          {"INSERT INTO sync_state (user_id, history_at, favourites_at) VALUES (?, ?, 0) ON DUPLICATE KEY UPDATE history_at = VALUES(history_at)", [user, now]}
        else
          {"INSERT INTO sync_state (user_id, history_at, favourites_at) VALUES (?, 0, ?) ON DUPLICATE KEY UPDATE favourites_at = VALUES(favourites_at)", [user, now]}
        end
      else
        if history? do
          {"INSERT INTO sync_state (user_id, history_at, favourites_at) VALUES (?, ?, 0) ON CONFLICT(user_id) DO UPDATE SET history_at = excluded.history_at", [user, now]}
        else
          {"INSERT INTO sync_state (user_id, history_at, favourites_at) VALUES (?, 0, ?) ON CONFLICT(user_id) DO UPDATE SET favourites_at = excluded.favourites_at", [user, now]}
        end
      end

    DB.query!(conn, sql, params)
  end

  # ---------------- merge ----------------

  def merge_history(conn, dialect, user, rows) do
    upsert =
      if dialect == "mysql" do
        "INSERT INTO sync_history (user_id, manga_id, created_at, updated_at, chapter_id, page, scroll, percent, chapters, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE created_at=VALUES(created_at), updated_at=VALUES(updated_at), chapter_id=VALUES(chapter_id), page=VALUES(page), scroll=VALUES(scroll), percent=VALUES(percent), chapters=VALUES(chapters), deleted_at=VALUES(deleted_at)"
      else
        "INSERT INTO sync_history (user_id, manga_id, created_at, updated_at, chapter_id, page, scroll, percent, chapters, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(user_id, manga_id) DO UPDATE SET created_at=excluded.created_at, updated_at=excluded.updated_at, chapter_id=excluded.chapter_id, page=excluded.page, scroll=excluded.scroll, percent=excluded.percent, chapters=excluded.chapters, deleted_at=excluded.deleted_at"
      end

    Enum.each(rows, fn row ->
      Manga.save_manga(conn, dialect, row["manga"])

      clock =
        case DB.query_one(conn, "SELECT updated_at, deleted_at FROM sync_history WHERE user_id = ? AND manga_id = ?", [user, row["manga_id"]]) do
          {:ok, [at, deleted]} -> %{exists: true, at: at, deleted: deleted}
          _ -> %{exists: false, at: 0, deleted: 0}
        end

      if history_accept?(clock, row) do
        DB.query!(conn, upsert, [user, row["manga_id"], row["created_at"], row["updated_at"], row["chapter_id"], row["page"], row["scroll"], row["percent"], row["chapters"], row["deleted_at"]])
      end
    end)
  end

  def merge_favourites(conn, dialect, user, categories, favourites) do
    ids =
      Enum.flat_map(categories ++ favourites, fn
        %{"category_id" => id} -> [id]
        _ -> []
      end)
      |> Enum.uniq()

    clocks = prefetch_category_clocks(conn, user, ids)

    clocks =
      Enum.reduce(categories, clocks, fn row, clocks ->
        clock = Map.get(clocks, row["category_id"], %{exists: false, at: 0, deleted: 0})

        if clock.exists and not accept_library_row(clock.at, clock.deleted, row["created_at"], row["deleted_at"]) do
          clocks
        else
          upsert_category(conn, dialect, user, row)
          Map.put(clocks, row["category_id"], %{exists: true, at: row["created_at"], deleted: row["deleted_at"]})
        end
      end)

    upsert_fav =
      if dialect == "mysql" do
        "INSERT INTO sync_favourites (user_id, manga_id, category_id, sort_key, pinned, created_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE sort_key=VALUES(sort_key), pinned=VALUES(pinned), created_at=VALUES(created_at), deleted_at=VALUES(deleted_at)"
      else
        "INSERT INTO sync_favourites (user_id, manga_id, category_id, sort_key, pinned, created_at, deleted_at) VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(user_id, manga_id, category_id) DO UPDATE SET sort_key=excluded.sort_key, pinned=excluded.pinned, created_at=excluded.created_at, deleted_at=excluded.deleted_at"
      end

    Enum.each(favourites, fn row ->
      cat = Map.get(clocks, row["category_id"])

      unless cat && cat.exists do
        raise MissingCategory, message: "favourite references a missing category"
      end

      Manga.save_manga(conn, dialect, row["manga"])

      clock =
        case DB.query_one(conn, "SELECT created_at, deleted_at FROM sync_favourites WHERE user_id = ? AND manga_id = ? AND category_id = ?", [user, row["manga_id"], row["category_id"]]) do
          {:ok, [at, deleted]} -> %{exists: true, at: at, deleted: deleted}
          _ -> %{exists: false, at: 0, deleted: 0}
        end

      if not clock.exists or accept_library_row(clock.at, clock.deleted, row["created_at"], row["deleted_at"]) do
        DB.query!(conn, upsert_fav, [user, row["manga_id"], row["category_id"], row["sort_key"], bool_int(row["pinned"]), row["created_at"], row["deleted_at"]])
      end
    end)
  end

  defp bool_int(true), do: 1
  defp bool_int(false), do: 0

  defp prefetch_category_clocks(_conn, _user, []), do: %{}

  defp prefetch_category_clocks(conn, user, ids) do
    ids
    |> Enum.chunk_every(500)
    |> Enum.reduce(%{}, fn chunk, acc ->
      placeholders = chunk |> Enum.map(fn _ -> "?" end) |> Enum.join(",")
      sql = "SELECT category_id, created_at, deleted_at FROM sync_categories WHERE user_id = ? AND category_id IN (#{placeholders})"
      rows = DB.query!(conn, sql, [user | chunk]).rows
      Enum.reduce(rows, acc, fn [id, at, deleted], a -> Map.put(a, id, %{exists: true, at: at, deleted: deleted}) end)
    end)
  end

  defp upsert_category(conn, dialect, user, row) do
    sql =
      if dialect == "mysql" do
        "INSERT INTO sync_categories (user_id, category_id, created_at, sort_key, track, title, sort_order, deleted_at, show_in_lib) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE created_at=VALUES(created_at), sort_key=VALUES(sort_key), track=VALUES(track), title=VALUES(title), sort_order=VALUES(sort_order), deleted_at=VALUES(deleted_at), show_in_lib=VALUES(show_in_lib)"
      else
        "INSERT INTO sync_categories (user_id, category_id, created_at, sort_key, track, title, sort_order, deleted_at, show_in_lib) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(user_id, category_id) DO UPDATE SET created_at=excluded.created_at, sort_key=excluded.sort_key, track=excluded.track, title=excluded.title, sort_order=excluded.sort_order, deleted_at=excluded.deleted_at, show_in_lib=excluded.show_in_lib"
      end

    DB.query!(conn, sql, [user, row["category_id"], row["created_at"], row["sort_key"], bool_int(row["track"]), Manga.truncate(row["title"], 120), row["order"], row["deleted_at"], bool_int(row["show_in_lib"])])
  end

  # ---------------- readback ----------------

  def read_history(conn, user) do
    ts = sync_ts(conn, user, "history_at")
    rows =
      DB.query!(conn, "SELECT h.manga_id, m.payload, h.created_at, h.updated_at, h.chapter_id, h.page, h.scroll, h.percent, h.chapters, h.deleted_at FROM sync_history h JOIN catalog_manga m ON m.id = h.manga_id WHERE h.user_id = ? ORDER BY h.manga_id", [user]).rows

    entries =
      Enum.map(rows, fn [mid, payload, created, updated, chapter, page, scroll, percent, chapters, deleted] ->
        %{
          "manga_id" => mid,
          "manga" => Jason.decode!(payload),
          "created_at" => created,
          "updated_at" => updated,
          "chapter_id" => chapter,
          "page" => page,
          "scroll" => Wire.f32(scroll),
          "percent" => Wire.f32(percent),
          "chapters" => chapters,
          "deleted_at" => deleted
        }
      end)

    {hydrate_entries(conn, entries), ts}
  end

  def read_favourites(conn, user) do
    ts = sync_ts(conn, user, "favourites_at")

    cats =
      DB.query!(conn, "SELECT category_id, created_at, sort_key, track, title, sort_order, deleted_at, show_in_lib FROM sync_categories WHERE user_id = ? ORDER BY category_id", [user]).rows
      |> Enum.map(fn [id, created, sort_key, track, title, order, deleted, show] ->
        %{"category_id" => id, "created_at" => created, "sort_key" => sort_key, "track" => track == 1, "title" => title, "order" => order, "deleted_at" => deleted, "show_in_lib" => show == 1}
      end)

    favs =
      DB.query!(conn, "SELECT f.manga_id, m.payload, f.category_id, f.sort_key, f.pinned, f.created_at, f.deleted_at FROM sync_favourites f JOIN catalog_manga m ON m.id = f.manga_id WHERE f.user_id = ? ORDER BY f.manga_id, f.category_id", [user]).rows
      |> Enum.map(fn [mid, payload, cat, sort_key, pinned, created, deleted] ->
        %{"manga_id" => mid, "manga" => Jason.decode!(payload), "category_id" => cat, "sort_key" => sort_key, "pinned" => pinned == 1, "created_at" => created, "deleted_at" => deleted}
      end)

    {cats, hydrate_entries(conn, favs), ts}
  end

  defp hydrate_entries(conn, entries) do
    manga = Enum.map(entries, & &1["manga"])
    hydrated = Manga.hydrate(conn, manga)

    entries
    |> Enum.zip(hydrated)
    |> Enum.map(fn {e, m} -> Map.put(e, "manga", m) end)
  end

  # ---------------- equality for 204 ----------------

  defp canon_manga(m) do
    tags =
      (m["tags"] || [])
      |> Enum.map(fn t -> %{"tag_id" => t["tag_id"], "title" => t["title"], "key" => t["key"], "source" => t["source"], "pinned" => Map.get(t, "pinned", false)} end)
      |> Enum.sort_by(& &1["tag_id"])

    %{
      "manga_id" => m["manga_id"],
      "title" => m["title"],
      "alt_title" => Map.get(m, "alt_title"),
      "url" => m["url"],
      "public_url" => m["public_url"],
      "rating" => Wire.f32(m["rating"] || 0),
      "content_rating" => Map.get(m, "content_rating"),
      "cover_url" => m["cover_url"],
      "large_cover_url" => Map.get(m, "large_cover_url"),
      "tags" => tags,
      "state" => Map.get(m, "state"),
      "author" => Map.get(m, "author"),
      "source" => m["source"],
      "nsfw" => Map.get(m, "nsfw", false)
    }
  end

  defp canon_history(rows) do
    Enum.map(rows, fn r ->
      Map.merge(r, %{"manga" => canon_manga(r["manga"]), "scroll" => Wire.f32(r["scroll"]), "percent" => Wire.f32(r["percent"])})
    end)
  end

  defp canon_favourites(rows) do
    Enum.map(rows, fn r -> Map.put(r, "manga", canon_manga(r["manga"])) end)
  end

  def equal_history?(a, b), do: canon_history(a) == canon_history(b)
  def equal_favourites?(a, b), do: canon_favourites(a) == canon_favourites(b)
  def equal_categories?(a, b), do: a == b
end
