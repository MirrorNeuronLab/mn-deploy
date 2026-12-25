# Start the runtime after a restart

These scripts are separate from the installer. Run the one for your computer
once, after MirrorNeuron is installed. Each starts the runtime right away too.

| Computer        | Enable                                                           | Disable                         | When the runtime starts |
| --------------- | ---------------------------------------------------------------- | ------------------------------- | ----------------------- |
| macOS           | `./autostart-macos.sh`                                           | `./autostart-macos.sh --remove` | At login                |
| Linux (systemd) | `./autostart-linux.sh`                                           | `./autostart-linux.sh --remove` | At boot                 |
| Windows         | `powershell -ExecutionPolicy Bypass -File autostart-windows.ps1` | Add `-Remove`                   | At login                |

On Linux, disabling also stops the runtime. The Linux installer already enables
this service.

If you set `MN_HOME` for your installation, set it when you run the script.

Logs are in `~/.mn/logs/autostart.log` on macOS, `%USERPROFILE%\.mn\autostart.log`
on Windows, and `journalctl --user` on Linux.
