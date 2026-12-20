defmodule Kotatsu.Limiter do
  @moduledoc "Fixed-window rate limiter mirroring the Go port: returns 0 when allowed, wait seconds when limited."

  use Agent

  def start_link(_), do: Agent.start_link(fn -> {%{}, 0} end, name: __MODULE__)

  def child_spec(opts), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}

  # ttl_ms window, limit per window. Returns wait seconds (ceil) or 0.
  def take(key, ttl_ms, limit) do
    now = System.monotonic_time(:millisecond)

    Agent.get_and_update(__MODULE__, fn {entries, next_cleanup} ->
      {entries, next_cleanup} =
        if now >= next_cleanup do
          {Map.reject(entries, fn {_k, {deadline, _}} -> now >= deadline end), now + 60_000}
        else
          {entries, next_cleanup}
        end

      case entries[key] do
        {deadline, used} when now < deadline ->
          cond do
            used >= limit ->
              {ceil_div(deadline - now, 1000), {entries, next_cleanup}}

            true ->
              {0, {Map.put(entries, key, {deadline, used + 1}), next_cleanup}}
          end

        _ ->
          if map_size(entries) >= 65_536 do
            # Mirror Go: a fresh key beyond the cap is rejected until cleanup.
            {ceil_div(ttl_ms, 1000), {entries, next_cleanup}}
          else
            {0, {Map.put(entries, key, {now + ttl_ms, 1}), next_cleanup}}
          end
      end
    end)
  end

  defp ceil_div(a, b), do: div(a + b - 1, b)
end

defmodule Kotatsu.PasswordGate do
  @moduledoc "Non-queuing semaphore for Argon2id work: acquire or be rejected immediately (503)."

  use Agent

  def start_link(limit), do: Agent.start_link(fn -> {0, limit} end, name: __MODULE__)

  def child_spec(limit), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [limit]}}

  def acquire do
    Agent.get_and_update(__MODULE__, fn {active, limit} ->
      if active < limit, do: {true, {active + 1, limit}}, else: {false, {active, limit}}
    end)
  end

  def release do
    Agent.update(__MODULE__, fn {active, limit} -> {max(active - 1, 0), limit} end)
  end
end
