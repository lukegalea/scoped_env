import Config

# A host turns the override path on in its own config/test.exs the same way.
if config_env() == :test do
  config :scoped_env, process_overrides?: true
end
