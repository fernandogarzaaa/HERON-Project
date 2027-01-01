#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>

int main(int argc, char **argv) {
    if (argc != 2 || atoi(argv[1]) <= 0) return 2;
    struct rusage_info_v6 r = {0};
    mach_timebase_info_data_t tb;
    if (mach_timebase_info(&tb) != KERN_SUCCESS ||
        proc_pid_rusage(atoi(argv[1]), RUSAGE_INFO_V6, (rusage_info_t *)&r) != 0) return 1;
    const double ns = (double)tb.numer / tb.denom;
    printf("{\"time_ns\":%.0f,\"cpu_ns\":%.0f,\"energy_nj\":%llu,"
           "\"interrupt_wakes\":%llu,\"package_wakes\":%llu,\"writes\":%llu,"
           "\"read_bytes\":%llu,\"write_bytes\":%llu,\"footprint\":%llu,\"peak_footprint\":%llu,\"resident\":%llu}\n",
           mach_absolute_time() * ns, (r.ri_user_time + r.ri_system_time) * ns,
           r.ri_energy_nj, r.ri_interrupt_wkups, r.ri_pkg_idle_wkups, r.ri_logical_writes,
           r.ri_diskio_bytesread, r.ri_diskio_byteswritten,
           r.ri_phys_footprint, r.ri_lifetime_max_phys_footprint, r.ri_resident_size);
}
