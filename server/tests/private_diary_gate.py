"""为私人日记双端测试切断回环连接，不调整主机或模拟器的网络设置。"""

import asyncio
import os


async def relay(reader, writer):
    try:
        while data := await reader.read(65536):
            writer.write(data)
            await writer.drain()
    except OSError:
        pass
    finally:
        writer.close()


async def main():
    if os.getenv("YY_ENV") != "test":
        raise RuntimeError("仅供独立本地测试服务使用")
    online = True
    connections = set()
    host = "127.0.0.1"

    async def proxy(reader, writer):
        if not online:
            writer.close()
            return
        try:
            upstream, target = await asyncio.open_connection(host, 19264)
        except OSError:
            writer.close()
            return
        if not online:
            target.close()
            writer.close()
            return
        connections.update([writer, target])
        try:
            await asyncio.gather(relay(reader, target), relay(upstream, writer))
        finally:
            connections.difference_update([writer, target])

    async def control(reader, writer):
        nonlocal online
        try:
            command = await asyncio.wait_for(reader.readline(), 3)
            if command not in (b"off\n", b"on\n"):
                return
            online = command == b"on\n"
            if not online:
                for connection in connections:
                    connection.close()
            writer.write(b"ok\n")
            await writer.drain()
        finally:
            writer.close()

    async with (
        await asyncio.start_server(proxy, host, 19265) as service,
        await asyncio.start_server(control, host, 19266) as switch,
    ):
        await asyncio.gather(service.serve_forever(), switch.serve_forever())


if __name__ == "__main__":
    asyncio.run(main())
