import Foundation
import Darwin
if CommandLine.arguments.contains("--ignore-term"){signal(SIGTERM,SIG_IGN)}
print("ready");fflush(stdout)
while true {sleep(1)}
