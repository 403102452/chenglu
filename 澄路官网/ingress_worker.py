"""Opt-in website worker. No root privileges, host network mutation or public listener."""
import argparse,fcntl,os,stat,time
from pathlib import Path
import server
import ingress_authority

def main():
    parser=argparse.ArgumentParser();parser.add_argument('--once',action='store_true');args=parser.parse_args()
    config=ingress_authority.configuration()
    # DB and schema must already have been initialized by the site.
    if not server.DB.is_file():raise SystemExit('请先初始化官网数据库')
    directory=server.DB.parent;info=directory.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid!=os.geteuid() or info.st_mode&0o077:raise SystemExit('官网数据目录权限不安全')
    path=directory/'ingress-worker.lock';fd=os.open(path,os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
    try:
        info=os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid!=os.geteuid() or info.st_mode&0o077 or info.st_nlink!=1:raise SystemExit('执行器工作锁不安全')
        try:fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:raise SystemExit('已有入口工作进程运行')
        worker=ingress_authority.Worker(server.connect,directory,config)
        while True:
            # A changed file cannot silently move known credentials to a new host.
            current=ingress_authority.configuration()
            if current!=config:raise SystemExit('入口配置已变化，请先核验旧入口权限和新配置')
            worker.run_once()
            if args.once:return
            time.sleep(5)
    finally:os.close(fd)

if __name__=='__main__':main()
