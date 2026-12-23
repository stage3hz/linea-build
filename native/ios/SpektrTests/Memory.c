#include <mach/mach.h>
#include <stdint.h>
#include <sys/resource.h>

// On Darwin getrusage(2) reports ru_maxrss in bytes. This includes runtime and inputs.
int64_t study_peak_rss_bytes(void) {
    struct rusage usage = {0};
    return getrusage(RUSAGE_SELF, &usage) == 0 ? (int64_t)usage.ru_maxrss : -1;
}
// Current physical footprint after timed work, distinct from peak RSS.
int64_t study_footprint_bytes(void) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t rc = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    if (rc != KERN_SUCCESS || count < TASK_VM_INFO_REV1_COUNT) return -1;
    return (int64_t)info.phys_footprint;
}
