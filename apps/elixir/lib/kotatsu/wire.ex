defmodule Kotatsu.Wire do
  @moduledoc """
  Wire encoding matching the Go port: rating/scroll/percent are Kotlin
  Float (32-bit) values whose JSON form is the shortest string that parses
  back to the same float32, with a decimal point for whole numbers.
  """

  # Round a JSON number to float32 precision (as a double holding that value).
  def f32(v) when is_integer(v), do: f32(v * 1.0)

  def f32(v) when is_float(v) do
    <<bin::binary-size(4)>> = <<v::float-size(32)>>
    <<r::float-size(32)>> = bin
    r
  end

  # Shortest decimal string that parses back to the same float32, Go-style.
  def f32_format(v) do
    r = f32(v)

    found =
      Enum.find_value(0..9, fn decimals ->
        s = :erlang.float_to_binary(r, [{:decimals, decimals}, :compact]) |> to_string()

        case Float.parse(s) do
          {parsed, ""} -> if f32(parsed) == r, do: s
          _ -> nil
        end
      end)

    s = found || (:erlang.float_to_binary(r, [:short]) |> to_string())
    if String.contains?(s, [".", "e", "E"]), do: s, else: s <> ".0"
  end

  def finite_number?(v), do: (is_integer(v) or is_float(v)) and not (is_float(v) and not finite_float?(v))
  defp finite_float?(v), do: v == v and v != :infinity and v != :"-infinity"

  def string(nil), do: "null"
  def string(s) when is_binary(s), do: Jason.encode!(s)

  def bool(true), do: "true"
  def bool(false), do: "false"
  def bool(nil), do: "null"

  def int(v) when is_integer(v), do: Integer.to_string(v)

  def nullable_string(nil), do: "null"
  def nullable_string(s), do: string(s)

  def tag_json(tag) do
    ~s({"tag_id":#{tag["tag_id"]},"title":#{string(tag["title"])},"key":#{string(tag["key"])},"source":#{string(tag["source"])},"pinned":#{bool(tag["pinned"] || false)}})
  end

  # Manga map with string keys as decoded from stored payload / input.
  def manga_json(m) do
    tags = m["tags"] || []
    tags_json = tags |> Enum.map(&tag_json/1) |> Enum.join(",")

    ~s({"manga_id":#{int(m["manga_id"])},"title":#{string(m["title"])},"alt_title":#{nullable_string(m["alt_title"])},"url":#{string(m["url"])},"public_url":#{string(m["public_url"])},"rating":#{f32_format(m["rating"])},"content_rating":#{nullable_string(m["content_rating"])},"cover_url":#{string(m["cover_url"])},"large_cover_url":#{nullable_string(m["large_cover_url"])},"tags":[#{tags_json}],"state":#{nullable_string(m["state"])},"author":#{nullable_string(m["author"])},"source":#{string(m["source"])},"nsfw":#{bool(m["nsfw"] || false)}})
  end

  def category_json(c) do
    ~s({"category_id":#{int(c["category_id"])},"created_at":#{int(c["created_at"])},"sort_key":#{int(c["sort_key"])},"track":#{bool(c["track"])},"title":#{string(c["title"])},"order":#{string(c["order"])},"deleted_at":#{int(c["deleted_at"])},"show_in_lib":#{bool(c["show_in_lib"])}})
  end

  def history_json(h) do
    ~s({"manga_id":#{int(h["manga_id"])},"manga":#{manga_json(h["manga"])},"created_at":#{int(h["created_at"])},"updated_at":#{int(h["updated_at"])},"chapter_id":#{int(h["chapter_id"])},"page":#{int(h["page"])},"scroll":#{f32_format(h["scroll"])},"percent":#{f32_format(h["percent"])},"chapters":#{int(h["chapters"])},"deleted_at":#{int(h["deleted_at"])}})
  end

  def favourite_json(f) do
    ~s({"manga_id":#{int(f["manga_id"])},"manga":#{manga_json(f["manga"])},"category_id":#{int(f["category_id"])},"sort_key":#{int(f["sort_key"])},"pinned":#{bool(f["pinned"])},"created_at":#{int(f["created_at"])},"deleted_at":#{int(f["deleted_at"])}})
  end

  def history_package(rows, timestamp) do
    inner = rows |> Enum.map(&history_json/1) |> Enum.join(",")
    ~s({"history":[#{inner}],"timestamp":#{int(timestamp)}})
  end

  def favourites_package(categories, favourites, timestamp) do
    cats = categories |> Enum.map(&category_json/1) |> Enum.join(",")
    favs = favourites |> Enum.map(&favourite_json/1) |> Enum.join(",")
    ~s({"categories":[#{cats}],"favourites":[#{favs}],"timestamp":#{int(timestamp)}})
  end
end
