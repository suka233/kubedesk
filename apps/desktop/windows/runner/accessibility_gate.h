#ifndef RUNNER_ACCESSIBILITY_GATE_H_
#define RUNNER_ACCESSIBILITY_GATE_H_

#include <windows.h>

// Installs the accessibility query filter. Call on the view's owning thread.
void InstallAccessibilityGate(HWND view);

#endif  // RUNNER_ACCESSIBILITY_GATE_H_
