#ifndef RUNNER_MEMORY_H_
#define RUNNER_MEMORY_H_

// Gives what Hon frees back to the system. Called before any other thread starts.
void give_memory_back();

#endif  // RUNNER_MEMORY_H_
