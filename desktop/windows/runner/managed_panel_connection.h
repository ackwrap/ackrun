#ifndef RUNNER_MANAGED_PANEL_CONNECTION_H_
#define RUNNER_MANAGED_PANEL_CONNECTION_H_

#include <cstdint>
#include <optional>
#include <string>

struct ManagedPanelConnection {
  int64_t pid;
  std::string record;
};

std::optional<ManagedPanelConnection> ReadManagedPanelConnection();

#endif  // RUNNER_MANAGED_PANEL_CONNECTION_H_
