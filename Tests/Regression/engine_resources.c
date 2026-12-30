// Keep Apple's versioned ABI and time conversion inside the installed SDK.
#include <errno.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <sys/resource.h>

int read_resources(int pid, uint64_t *out) {
    struct rusage_info_v6 r = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&r) != 0)
        return errno ? errno : EIO;
    mach_timebase_info_data_t timebase;
    if (mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.denom) return EIO;
    out[0] = (uint64_t)((__uint128_t)(r.ri_user_time + r.ri_system_time) *
                        timebase.numer / timebase.denom);
    out[1] = r.ri_cycles;
    out[2] = r.ri_instructions;
    out[3] = r.ri_energy_nj;
    out[4] = r.ri_resident_size;
    out[5] = r.ri_phys_footprint;
    out[6] = r.ri_lifetime_max_phys_footprint;
    out[7] = r.ri_pageins;
    return 0;
}
