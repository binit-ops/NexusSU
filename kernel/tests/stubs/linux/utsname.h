#pragma once
/* Matches the layout of the real struct new_utsname closely enough for
 * nexussu_scrub_utsname's string-blanking logic to be exercised. */
struct new_utsname {
	char sysname[65];
	char nodename[65];
	char release[65];
	char version[65];
	char machine[65];
	char domainname[65];
};
