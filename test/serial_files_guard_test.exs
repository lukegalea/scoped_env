defmodule ScopedEnv.SerialFilesGuardTest do
  # guard_test and guard_case_test write fixture sources whose text holds the calls the guard
  # refuses; nothing in them runs.
  use ScopedEnv.Guard.Case,
    serial_seed: [],
    global_write_allow: ["test/guard_test.exs", "test/guard_case_test.exs"]
end
