#ifndef RUNNER_PROCESS_EXIT_H_
#define RUNNER_PROCESS_EXIT_H_

#include <stdint.h>

struct ExitQuery {
  int64_t previous_run;
  int64_t current_run;
  int pid;
};

struct SignalExit {
  int64_t time_ms;
  int signal;
};

SignalExit last_signal_exit(const ExitQuery& query);

#endif
