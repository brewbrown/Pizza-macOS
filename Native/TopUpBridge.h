// SPDX-License-Identifier: MPL-2.0
#pragma once
#include "BundleEvents.h"
int PizzaReturnSnapshot(int *mask);
int PizzaReturnWrite(int level);
int PizzaUserReady(void);
int PizzaReturnArm(void);
int PizzaReturnWait(int queue, int seconds);
