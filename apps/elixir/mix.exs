defmodule Kotatsu.MixProject do
  use Mix.Project

  def project do
    [
      app: :kotatsu,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [kotatsu: [include_executables_for: [:unix]]]
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto, :ssl, :public_key, :inets, :db_connection, :exqlite, :myxql,
     :bandit, :plug, :jason, :argon2_elixir, :gen_smtp],
     mod: {Kotatsu.Application, []}]
  end

  defp deps do
    [
      {:bandit, "~> 1.0"},
      {:plug, "~> 1.18"},
      {:jason, "~> 1.4"},
      {:argon2_elixir, "~> 4.0"},
      {:db_connection, "~> 2.0"},
      {:exqlite, "~> 0.29"},
      {:myxql, "~> 0.7"},
      {:gen_smtp, "~> 1.2"}
    ]
  end
end
