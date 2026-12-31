"""Shared JSX component catalog and compilation for native answers."""

import asyncio
import json
import os
import re
from pathlib import Path

LAB = Path(__file__).resolve().parents[2] / "visual-lab"
COMPONENTS = json.loads((LAB / "components.json").read_text())


async def compile_answer(raw, *, preview=False):
    code = raw.strip()
    if match := re.fullmatch(r"```[\w-]*\n(.*?)\n?```", code, re.DOTALL):
        code = match[1].strip()
    if not code or len(code) > 32000:
        raise ValueError("Answer size")
    code = re.sub(r"^export\s+default\s+", "", code)
    if not re.match(r"function\s+Answer\s*\(", code):
        raise ValueError("Expected Answer")
    process = await asyncio.create_subprocess_exec(
        "node",
        str(LAB / "compile.mjs"),
        "--preview" if preview else "--canvas",
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
        env={"PATH": os.environ["PATH"]},
    )
    try:
        async with asyncio.timeout(5):
            js, _ = await process.communicate(code.encode())
    finally:
        if process.returncode is None:
            process.kill()
            await process.wait()
    if process.returncode or not js or len(js) > 100000:
        raise ValueError("Invalid JSX")
    return code, js.decode()
