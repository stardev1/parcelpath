# ParcelPath monitoring

scripts/monitor.sh checks root disk usage (85% limit), memory usage (90% limit),
nginx, PostgreSQL, Redis and parcelpath-api. It requires HTTP success and
status, database and cache all equal to "ok" from the local health endpoint.
It prints timestamped results, appends them to /var/log/parcelpath-monitor.log,
and exits 0 for success or 1 for any failed check or log write.
It does not send notifications or restart services.

## Install on EC2

Copy scripts/monitor.sh and infra/cron/parcelpath-monitor to EC2.
From the uploaded project folder run:

```bash
sudo install -o root -g root -m 755 scripts/monitor.sh /usr/local/bin/parcelpath-monitor
sudo /usr/local/bin/parcelpath-monitor
echo "Monitor exit code: $?"
```

Only after manual checks pass, install the five-minute schedule:

```bash
sudo install -o root -g root -m 644 infra/cron/parcelpath-monitor /etc/cron.d/parcelpath-monitor
sudo systemctl enable --now cron
sudo cat /etc/cron.d/parcelpath-monitor
```

This system cron file includes the root user field. It does not appear in
crontab -l. Do not duplicate it in a user crontab.

## Evidence

Capture the manual monitor results, exit code and system cron file.
After the next five-minute boundary:

```bash
sudo tail -30 /var/log/parcelpath-monitor.log
sudo tail -30 /var/log/parcelpath-monitor-cron.log
```

The second log captures cron output/errors. LOG_FILE, DISK_LIMIT, MEMORY_LIMIT
and HEALTH_URL can be overridden in the environment. The default health URL
is http://127.0.0.1:3000/api/health. Credentials are not read or printed.
