// SPDX-License-Identifier: MPL-2.0
#pragma once
#include "Confirm.h"

int PizzaSessionReady(void);
int PizzaSessionInstallSignals(void);
int PizzaSessionStopped(void);
// On failure or an unrecognized preference format, returns -1.
int PizzaSessionGet(void);
// 1 = preference read back and notification sent, 0 = no write, -1 = uncertain.
// Registration and actual charging behavior are independently verified by Swift.
int PizzaSessionChange(int expected, int target);
// Signal a previously verified preference, without writing it again.
void PizzaSessionRemind(int target);
int PizzaAcceptCheck(void);

int PizzaControlAlive(int fd);
int PizzaControlStart(void);
int PizzaControlNext(int timeoutSeconds);
int PizzaControlArm(int fd);
void PizzaControlDisarm(void);
int PizzaControlOwner(int fd);
unsigned int PizzaConsoleUser(void);
int PizzaOtherController(void);
int PizzaPowerInterface(void);

void PizzaControlPins(const char *current, const char *candidate);
int PizzaControlCandidate(int fd);
int PizzaTransferPrepare(int fd);
void PizzaTransferFinish(int commit);
