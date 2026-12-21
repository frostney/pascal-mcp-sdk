package main

/*
#include <libproc.h>
#include <sys/resource.h>
static int usage(int pid, unsigned long long *rss, unsigned long long *used) {
  struct rusage_info_v2 ru;
  if (proc_pid_rusage(pid, RUSAGE_INFO_V2,(rusage_info_t*)&ru) != 0) return 1;
  *rss = ru.ri_resident_size;
  *used = ru.ri_user_time + ru.ri_system_time;
  return 0;
}
*/
import "C"

func processUsage(pid int) procStats {
	var rss, used C.ulonglong
	if C.usage(C.int(pid), &rss, &used) != 0 {
		return procStats{}
	}
	return procStats{Procs: 1, RSSKB: int64(rss / 1024), CPUTicks: int64(used / 10_000_000)}
}

const maxRSSUnit = 1024
