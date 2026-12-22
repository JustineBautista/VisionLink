# Battery level on the phone

The app shows the glasses' battery (percent, and a plug sign while charging)
on the **Glasses** tab and at the top of the **Live** tab. It turns red at
20 % and below.

A Raspberry Pi can't measure its own battery, so this needs a battery board
that reports it. `battery.py` reads these, picking the first one it finds:

| Board | How it's read |
|---|---|
| PiSugar 2 / 3 | `pisugar-server` (installed by PiSugar's setup script) |
| MAX17048 / MAX17043 fuel gauge | I2C address `0x36` |
| Waveshare UPS HAT (C) for Pi Zero, other INA219 boards | I2C `0x43` / `0x42` / `0x41` / `0x40`, percent from the battery voltage |
| Boards with a Linux driver | `/sys/class/power_supply/*/capacity` |

A plain USB power bank can't report its level. With no board, the app
shows "—" for the battery.

## 1. Set up the Pi

Copy `battery.py` next to `visionlink_service.py`, then:

```bash
sudo raspi-config nonint do_i2c 0     # turn on I2C
sudo apt install -y python3-smbus2 i2c-tools
i2cdetect -y 1                        # your board's address should show up
python3 battery.py                    # prints the battery every 3 seconds
```

## 2. Connect it to the service

In `visionlink_service.py`, next to the other handlers in `_handlers`:

```python
from battery import BatteryMonitor

# send_to_phone(msg_dict) must send one message to the phone, the same way
# the service sends "done" or "settings".
battery = BatteryMonitor(send=send_to_phone)
battery.start()
_handlers["get_battery"] = battery.send_now
```

Adjust `send_to_phone` to whatever your service uses, then
`sudo systemctl restart visionlink`.

## Options

Set these in `/etc/systemd/system/visionlink.service` (`Environment=...`):

- `VISIONLINK_BATTERY=pisugar|max17048|ina219|ina219:0x43|sysfs|none`: use
  this board instead of searching.
- `VISIONLINK_BATTERY_INVERT=1`: an INA219 board shows "charging" the wrong
  way round.

## Messages

| Direction | `type` | Fields |
|---|---|---|
| phone → glasses | `get_battery` | |
| glasses → phone | `battery` | `percent` (0–100, or `null` with no board), `charging` (`true` / `false` / `null`), `source` |

The glasses send `battery` whenever the level or charging changes, and at
least once a minute. The phone asks with `get_battery` when it connects and
every minute after that.
