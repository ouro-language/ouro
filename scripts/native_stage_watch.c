/*
 * Outside observer for a single Windows compiler or test invocation.
 * Build once with the hosted tools. The observed image has no link to this
 * program. Only the image joins the new job, before its first instruction.
 */
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#include <psapi.h>
#include <io.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <stdio.h>
#include <stdlib.h>
#include <wchar.h>

#define COUNT(a) (sizeof(a) / sizeof((a)[0]))
#define REQUIRED (JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS)

static _Noreturn void fail(const char *where)
{
	fprintf(stderr, "native-stage-watch: %s (%lu)\n", where, GetLastError());
	exit(1);
}

static HANDLE child_file(LPCWSTR path, DWORD access, DWORD creation)
{
	SECURITY_ATTRIBUTES security = {sizeof(security), NULL, TRUE};
	DWORD sharing = access == GENERIC_READ ? FILE_SHARE_READ | FILE_SHARE_WRITE : FILE_SHARE_READ;
	HANDLE file = CreateFileW(path, access, sharing, &security, creation,
				   FILE_ATTRIBUTE_NORMAL, NULL);
	if (file == INVALID_HANDLE_VALUE)
		fail("redirect standard handle");
	return file;
}

/* The plan is exactly one UTF-16LE command line, without BOM or terminator.
 * Use an explicit application name. Never rely on shell, cwd or PATH search. */
static void read_command(LPCWSTR path, LPWSTR line, DWORD capacity)
{
	HANDLE input = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ, NULL,
				    OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	LARGE_INTEGER size;
	DWORD used;
	if (input == INVALID_HANDLE_VALUE || !GetFileSizeEx(input, &size) ||
	    size.QuadPart < 2 || size.QuadPart >= capacity * 2 || size.QuadPart % 2 ||
	    !ReadFile(input, line, (DWORD)size.QuadPart, &used, NULL) ||
	    used != size.QuadPart || !CloseHandle(input))
		fail("read command");
	line[used / 2] = 0;
	if (line[0] == 0xfeff || wcslen(line) != used / 2)
		fail("invalid command");
}

static void json_string(FILE *out, LPCWSTR value)
{
	fputc('"', out);
	for (; *value; value++) {
		if (*value < 32 || *value > 126 || *value == '"' || *value == '\\')
			fprintf(out, "\\u%04x", (unsigned)*value);
		else
			fputc(*value, out);
	}
	fputc('"', out);
}

static void job_info(HANDLE job, JOBOBJECTINFOCLASS kind, LPVOID value, DWORD size)
{
	if (!QueryInformationJobObject(job, kind, value, size, NULL))
		fail("query job");
}

static void check_limits(HANDLE job, JOBOBJECT_EXTENDED_LIMIT_INFORMATION *limits)
{
	job_info(job, JobObjectExtendedLimitInformation, limits, sizeof(*limits));
	DWORD flags = limits->BasicLimitInformation.LimitFlags;
	if ((flags & REQUIRED) != REQUIRED ||
	    (flags & (JOB_OBJECT_LIMIT_BREAKAWAY_OK | JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK)) ||
	    limits->BasicLimitInformation.ActiveProcessLimit != 1) {
		fprintf(stderr, "flags=%lu limit=%lu\n", flags, limits->BasicLimitInformation.ActiveProcessLimit);
		fail("missing process restrictions");
	}
}

static void supervise(HANDLE job, PROCESS_INFORMATION *process, FILE *out, ULONGLONG start)
{
	JOBOBJECT_BASIC_ACCOUNTING_INFORMATION status;
	JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits;
	PROCESS_MEMORY_COUNTERS memory = {0};
	SIZE_T peak = 0;
	DWORD code;
	unsigned ticks = 0;
	for (;;) {
		DWORD state = WaitForSingleObject(process->hProcess, 1000);
		if (GetProcessMemoryInfo(process->hProcess, &memory, sizeof(memory)) &&
		    memory.PeakWorkingSetSize > peak)
			peak = memory.PeakWorkingSetSize;
		if (state == WAIT_OBJECT_0)
			break;
		if (state != WAIT_TIMEOUT)
			fail("wait on process");
		if (++ticks % 60 == 0) {
			check_limits(job, &limits);
			printf("pid=%lu elapsed=%llu s peak_commit=%llu MiB peak_rss=%llu MiB\n",
			       process->dwProcessId, (GetTickCount64() - start) / 1000,
			       limits.PeakJobMemoryUsed >> 20, peak >> 20);
			fflush(stdout);
		}
	}
	if (!GetExitCodeProcess(process->hProcess, &code))
		fail("exit code");
	/* The kernel signals the process and debits its Job asynchronously. */
	for (int retry = 0; retry <= 500; retry++) {
		job_info(job, JobObjectBasicAccountingInformation, &status, sizeof(status));
		if (status.ActiveProcesses == 0)
			break;
		Sleep(10);
	}
	check_limits(job, &limits);
	fprintf(out, ",\"exit_code\":%lu,\"elapsed_ms\":%llu,\"peak_working_set_bytes\":%llu,"
		"\"peak_commit_bytes\":%llu,\"user_100ns\":%lld,\"kernel_100ns\":%lld,"
		"\"job_flags\":%lu,\"active_limit\":%lu,\"total_processes\":%lu,"
		"\"active_processes\":%lu,\"terminated_by_limit\":%lu}\n",
		code, GetTickCount64() - start, peak, limits.PeakJobMemoryUsed,
		status.TotalUserTime.QuadPart, status.TotalKernelTime.QuadPart,
		limits.BasicLimitInformation.LimitFlags, limits.BasicLimitInformation.ActiveProcessLimit,
		status.TotalProcesses, status.ActiveProcesses, status.TotalTerminatedProcesses);
	if (ferror(out) || fclose(out))
		fail("write observation");
	if (status.TotalProcesses != 1 || status.ActiveProcesses || status.TotalTerminatedProcesses)
		fail("unexpected child process or limit event");
	printf("pid=%lu exit=%lu total_processes=%lu peak_commit=%llu bytes\n",
	       process->dwProcessId, code, status.TotalProcesses, limits.PeakJobMemoryUsed);
}

int wmain(int argc, wchar_t **argv)
{
	static wchar_t line[32768], path[32768], actual[32768], cwd[32768];
	static wchar_t system_root[32768], temp[32768], environment[32768];
	if (argc != 5 || sizeof(void *) != 8)
		fail("expected command, stdout, stderr, report on x64");
	read_command(argv[1], line, COUNT(line));
	int count = 0;
	LPWSTR *words = CommandLineToArgvW(line, &count);
	if (!words || !count || !*words[0])
		fail("parse command");
	DWORD length = GetFullPathNameW(words[0], COUNT(path), path, NULL);
	if (!length || length >= COUNT(path))
		fail("application path");
	length = GetCurrentDirectoryW(COUNT(cwd), cwd);
	if (!length || length >= COUNT(cwd))
		fail("working directory");
	length = GetWindowsDirectoryW(system_root, COUNT(system_root));
	if (!length || length >= COUNT(system_root))
		fail("Windows directory");
	length = GetTempPathW(COUNT(temp), temp);
	if (!length || length >= COUNT(temp))
		fail("temporary directory");
	int end = swprintf(environment, COUNT(environment),
			   L"PATH=%lcSystemRoot=%ls%lcTEMP=%ls%lcTMP=%ls%lcwindir=%ls",
			   0, system_root, 0, temp, 0, temp, 0, system_root);
	if (end <= 0 || (size_t)end + 1 >= COUNT(environment))
		fail("minimal environment");
	environment[end + 1] = 0;

	HANDLE job = CreateJobObjectW(NULL, NULL);
	JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
	limits.BasicLimitInformation.LimitFlags = REQUIRED;
	limits.BasicLimitInformation.ActiveProcessLimit = 1;
	if (!job || !SetInformationJobObject(job, JobObjectExtendedLimitInformation,
					      &limits, sizeof(limits)))
		fail("create job");
	check_limits(job, &limits);

	STARTUPINFOW startup = {0};
	PROCESS_INFORMATION process = {0};
	startup.cb = sizeof(startup);
	startup.dwFlags = STARTF_USESTDHANDLES;
	startup.hStdInput = child_file(L"NUL", GENERIC_READ, OPEN_EXISTING);
	startup.hStdOutput = child_file(argv[2], GENERIC_WRITE, CREATE_NEW);
	startup.hStdError = child_file(argv[3], GENERIC_WRITE, CREATE_NEW);
	int report = _wopen(argv[4], _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY | _O_NOINHERIT,
			     _S_IREAD | _S_IWRITE);
	FILE *out = report < 0 ? NULL : _fdopen(report, "wb");
	if (!out)
		fail("open observation");
	fprintf(out, "{\"observer_pid\":%lu,\"cwd\":", GetCurrentProcessId());
	json_string(out, cwd);
	fputs(",\"command_line\":", out);
	json_string(out, line);
	fputs(",\"argv\":[", out);
	for (int i = 0; i < count; i++) {
		if (i)
			fputc(',', out);
		json_string(out, words[i]);
	}
	LocalFree(words);
	fputs("],\"environment\":{", out);
	for (wchar_t *word = environment; *word; word += wcslen(word) + 1) {
		wchar_t *separator = wcschr(word, '=');
		if (!separator)
			fail("invalid environment");
		if (word != environment)
			fputc(',', out);
		*separator = 0;
		json_string(out, word);
		*separator = '=';
		fputc(':', out);
		json_string(out, separator + 1);
	}
	fputc('}', out);
	ULONGLONG start = GetTickCount64();
	if (!CreateProcessW(path, line, NULL, NULL, TRUE, CREATE_SUSPENDED | CREATE_UNICODE_ENVIRONMENT,
			    environment, cwd, &startup, &process))
		fail("CreateProcessW");
	if (!AssignProcessToJobObject(job, process.hProcess)) {
		DWORD error = GetLastError();
		TerminateProcess(process.hProcess, 1);
		SetLastError(error);
		fail("assign suspended process");
	}
	BOOL member = FALSE;
	DWORD capacity = COUNT(actual);
	if (!IsProcessInJob(process.hProcess, job, &member) || !member ||
	    !QueryFullProcessImageNameW(process.hProcess, 0, actual, &capacity) ||
	    _wcsicmp(actual, path))
		fail("process identity");
	JOBOBJECT_BASIC_ACCOUNTING_INFORMATION initial;
	job_info(job, JobObjectBasicAccountingInformation, &initial, sizeof(initial));
	if (initial.TotalProcesses != 1 || initial.ActiveProcesses != 1)
		fail("unexpected initial job membership");
	fprintf(out, ",\"pid\":%lu,\"thread_id\":%lu,\"initial_active\":%lu,\"image\":",
		process.dwProcessId, process.dwThreadId, initial.ActiveProcesses);
	json_string(out, actual);
	if (fflush(out) || ResumeThread(process.hThread) != 1)
		fail("start contained process");
	CloseHandle(process.hThread);
	CloseHandle(startup.hStdInput);
	CloseHandle(startup.hStdOutput);
	CloseHandle(startup.hStdError);
	supervise(job, &process, out, start);
	CloseHandle(process.hProcess);
	CloseHandle(job);
	return 0;
}
