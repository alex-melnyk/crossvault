#ifndef CROSSVAULT_LINUX_SERIAL_WORKER_H_
#define CROSSVAULT_LINUX_SERIAL_WORKER_H_

#include <condition_variable>
#include <deque>
#include <functional>
#include <mutex>
#include <thread>

namespace crossvault_linux {

// Runs tasks one at a time, in the order they were posted, on its own
// thread.
//
// libsecret's calls block on D-Bus, and on the user when a keyring must be
// unlocked, so they never run on the platform thread. One thread for the
// whole process also serializes the operations of every engine and isolate.
class SerialWorker {
 public:
  using Task = std::function<void()>;

  // The worker shared by every plugin instance. It is never destroyed, so a
  // task still running at shutdown cannot use a destroyed worker.
  static SerialWorker& Shared();

  SerialWorker();

  // Runs the tasks still queued, then stops the thread.
  ~SerialWorker();

  SerialWorker(const SerialWorker&) = delete;
  SerialWorker& operator=(const SerialWorker&) = delete;

  void Post(Task task);

 private:
  void Run();

  std::mutex mutex_;
  std::condition_variable ready_;
  std::deque<Task> tasks_;
  bool stopping_ = false;
  std::thread thread_;
};

}  // namespace crossvault_linux

#endif  // CROSSVAULT_LINUX_SERIAL_WORKER_H_
