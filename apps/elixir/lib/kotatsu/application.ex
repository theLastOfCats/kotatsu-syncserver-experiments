defmodule Kotatsu.Application do
  use Application

  alias Kotatsu.{Config, DB, Limiter, PasswordGate}

  @impl true
  def start(_type, _args) do
    cfg = Config.load!()
    Application.put_env(:kotatsu, :config, cfg)

    ip = bind_ip(cfg.bind_host)

    children = [
      Limiter,
      PasswordGate.child_spec(cfg.password_concurrency),
      DB.child_spec(cfg)
    ]

    {:ok, sup} = Supervisor.start_link(children, strategy: :one_for_one)
    # Migrate before exposing the listener: GET / would answer "Alive"
    # before tables exist, making readiness probes lie.
    DB.migrate!(cfg)

    case Supervisor.start_child(sup, {Bandit, plug: Kotatsu.Router, port: cfg.port, ip: ip}) do
      {:ok, _pid} -> {:ok, sup}
      {:error, reason} -> raise "Bandit failed to start: #{inspect(reason)}"
    end
  end

  defp bind_ip(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, addr} ->
        addr

      _ ->
        case :inet.gethostbyname(String.to_charlist(host)) do
          {:ok, {:hostent, _name, _aliases, _type, _len, [addr | _]}} -> addr
          _ -> raise ArgumentError, "cannot resolve BIND_HOST #{host}"
        end
    end
  end

  def config, do: Application.get_env(:kotatsu, :config)
end
