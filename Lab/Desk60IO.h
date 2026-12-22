// SPDX-License-Identifier: MPL-2.0
#pragma once
int labSavedLimit(void);
int labRecoverable(void);
void labObserveExternalChange(void);
int labCommitLimit(int old, int next);
int labArmed(void);
int labStopping(void);
