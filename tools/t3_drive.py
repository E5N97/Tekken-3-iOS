#!/usr/bin/env python3
"""Drive the dev runtime over its TCP debug server (port 4370): press buttons, take screenshots.
Usage: t3_drive.py "start:0.3 wait:2 shot:/path.png cross x3 down ..."
Steps: <button>[xN] (tap), wait:<s>, shot:<png>, hold:<button>:<s>, p2:<button> (port 2 tap), frame."""
import json, os, socket, sys, time

BTN = {"select": 0, "l3": 1, "r3": 2, "start": 3, "up": 4, "right": 5, "down": 6, "left": 7,
       "l2": 8, "r2": 9, "l1": 10, "r1": 11, "triangle": 12, "circle": 13, "cross": 14, "square": 15}

class Client:
    # The server answers one request per connection.
    def __init__(self, port=4370):
        self.port = port
        self.id = 0
    def cmd(self, cmd, **kw):
        self.id += 1
        kw.update(id=self.id, cmd=cmd)
        with socket.create_connection(("127.0.0.1", self.port), timeout=30) as s:
            s.sendall((json.dumps(kw) + "\n").encode())
            line = s.makefile("r").readline()
        return json.loads(line) if line.strip() else {}

def mask(names):
    m = 0xFFFF
    for n in names:
        m &= ~(1 << BTN[n])
    return m

def main(script, port=4370):
    c = Client(port)
    for step in script.split():
        if step.startswith("wait:"):
            time.sleep(float(step[5:]))
        elif step.startswith("shot:"):
            print(c.cmd("screenshot", path=step[5:]))
        elif step == "frame":
            print(c.cmd("frame"))
        elif step.startswith("hold:"):
            _, b, secs = step.split(":")
            c.cmd("set_input", buttons=mask(b.split("+")))
            time.sleep(float(secs))
            c.cmd("clear_input")
        else:
            pad = 1
            if step.startswith("p2:"):
                pad, step = 2, step[3:]
            n = 1
            if "x" in step and step.split("x")[-1].isdigit():
                step, n = step.rsplit("x", 1)[0], int(step.rsplit("x", 1)[1])
            for _ in range(n):
                kw = {"port": 2} if pad == 2 else {}
                if os.environ.get("T3_DRIVE_HOST"):  # a virtual P1 gamepad on the normal input path
                    kw["layer"] = "host"
                c.cmd("set_input", buttons=mask(step.split("+")), **kw)
                time.sleep(0.12)
                c.cmd("clear_input", **kw)
                time.sleep(0.25)

if __name__ == "__main__":
    main(" ".join(sys.argv[1:]))
