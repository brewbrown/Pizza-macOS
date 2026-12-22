// SPDX-License-Identifier: MPL-2.0
#pragma once
// Read-only. -1 means that the OS did not provide a recognized state.
int PizzaReadFullRequest(void);

// Advisory liveness only. No notification can authorize a setting change.
int PizzaSessionPost(int level, int lowering);
int PizzaSessionListen(int level, int lowering);
int PizzaSessionPulse(int token);
void PizzaSessionForget(int token);
int PizzaRequestCheck(void);
int PizzaControlRequest(int action, const unsigned char *sessionID);
