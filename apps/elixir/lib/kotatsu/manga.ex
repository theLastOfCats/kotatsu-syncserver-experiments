defmodule Kotatsu.Manga do
  @moduledoc "Global manga/tag catalog, mirroring the Go port's normalization and storage."

  alias Kotatsu.{DB, Wire}

  @content_ratings ["SAFE", "SUGGESTIVE", "ADULT"]
  @states ["ONGOING", "FINISHED", "ABANDONED", "PAUSED", "UPCOMING"]

  def truncate(nil, _n), do: nil
  def truncate(s, n) when is_binary(s), do: String.slice(s, 0, n)

  defp enum_value(v, allowed), do: if v in allowed, do: v, else: nil

  def normalize(m) do
    tags =
      (m["tags"] || [])
      |> Enum.map(fn t ->
        %{
          "tag_id" => t["tag_id"],
          "title" => truncate(t["title"], 64),
          "key" => truncate(t["key"], 120),
          "source" => truncate(t["source"], 32),
          "pinned" => t["pinned"] || false
        }
      end)
      |> Enum.uniq_by(& &1["tag_id"])

    core = %{
      "manga_id" => m["manga_id"],
      "title" => truncate(m["title"], 100),
      "alt_title" => truncate(m["alt_title"], 100),
      "url" => truncate(m["url"], 255),
      "public_url" => truncate(m["public_url"], 255),
      "rating" => Wire.f32(m["rating"]),
      "content_rating" => enum_value(m["content_rating"], @content_ratings),
      "cover_url" => truncate(m["cover_url"], 255),
      "large_cover_url" => truncate(m["large_cover_url"], 255) || "",
      "tags" => tags,
      "state" => enum_value(m["state"], @states),
      "author" => truncate(m["author"], 64),
      "source" => truncate(m["source"], 32),
      "nsfw" => m["nsfw"] || false
    }

    core
  end

  def save_manga(conn, dialect, manga) do
    m = normalize(manga)
    tags = m["tags"]
    payload = Wire.manga_json(%{m | "tags" => []})

    {manga_sql, tag_sql, link_sql} =
      if dialect == "mysql" do
        {"INSERT INTO catalog_manga (id, payload) VALUES (?, ?) ON DUPLICATE KEY UPDATE payload = VALUES(payload)",
         "INSERT INTO catalog_tags (id, payload) VALUES (?, ?) ON DUPLICATE KEY UPDATE payload = VALUES(payload)",
         "INSERT IGNORE INTO catalog_manga_tags (manga_id, tag_id) VALUES (?, ?)"}
      else
        {"INSERT INTO catalog_manga (id, payload) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload",
         "INSERT INTO catalog_tags (id, payload) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET payload = excluded.payload",
         "INSERT OR IGNORE INTO catalog_manga_tags (manga_id, tag_id) VALUES (?, ?)"}
      end

    DB.query!(conn, manga_sql, [m["manga_id"], payload])

    Enum.each(tags, fn tag ->
      DB.query!(conn, tag_sql, [tag["tag_id"], Wire.tag_json(tag)])
      DB.query!(conn, link_sql, [m["manga_id"], tag["tag_id"]])
    end)

    m
  end

  # Attach tags to manga maps (deck of payload-decoded maps in place via returned list).
  def hydrate(conn, manga_list) do
    by_id =
      Enum.reduce(manga_list, %{}, fn m, acc ->
        Map.update(acc, m["manga_id"], [m], &[m | &1])
      end)

    ids = by_id |> Map.keys() |> Enum.sort()

    tags_by_manga =
      ids
      |> Enum.chunk_every(500)
      |> Enum.reduce(%{}, fn chunk, acc ->
        placeholders = chunk |> Enum.map(fn _ -> "?" end) |> Enum.join(",")
        sql = "SELECT mt.manga_id, t.payload FROM catalog_manga_tags mt JOIN catalog_tags t ON t.id = mt.tag_id WHERE mt.manga_id IN (#{placeholders}) ORDER BY mt.manga_id, mt.tag_id"
        rows = DB.query!(conn, sql, chunk).rows

        Enum.reduce(rows, acc, fn [mid, payload], a ->
          {:ok, tag} = Jason.decode(payload)
          Map.update(a, mid, [tag], &[tag | &1])
        end)
      end)

    Enum.map(manga_list, fn m ->
      tags = tags_by_manga |> Map.get(m["manga_id"], []) |> Enum.reverse()
      Map.put(m, "tags", tags)
    end)
  end

  def read_one(conn, id) do
    case DB.query_one(conn, "SELECT payload FROM catalog_manga WHERE id = ?", [id]) do
      {:ok, [payload]} ->
        {:ok, Jason.decode!(payload)}

      _ ->
        :error
    end
  end

  def read_page(conn, offset, limit) do
    rows = DB.query!(conn, "SELECT payload FROM catalog_manga ORDER BY id LIMIT ? OFFSET ?", [limit, offset]).rows
    manga = Enum.map(rows, fn [payload] -> Jason.decode!(payload) end)
    hydrate(conn, manga)
  end
end
