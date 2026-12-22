defmodule ScopedEnv.MixProject do
  use Mix.Project

  @version "0.3.0"
  @source_url "https://github.com/lukegalea/scoped_env"

  def project do
    [
      app: :scoped_env,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "Application and OS environment reads that a test can override for its own process tree, " <>
          "so tests that change configuration can run async.",
      package: [licenses: ["MIT"], links: %{"GitHub" => @source_url}],
      source_url: @source_url,
      docs: [main: "readme", extras: ["README.md", "CHANGELOG.md"]]
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp deps do
    [
      {:telemetry, "~> 1.0", optional: true},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end
end
