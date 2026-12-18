/// Local IPC listener: Windows named pipe (`PIPE_REJECT_REMOTE_CLIENTS`, first-instance guard)
/// or POSIX Unix domain socket. Newline-delimited JSON-RPC 2.0.
module arm.engine.ipc;

import core.atomic : atomicOp;
import core.thread : Thread;

import arm.client.transport : Connection, LineReader;
import arm.engine.rpc : Dispatcher;

shared int openClients;

class AddressInUse : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

private void serveConnection(Connection c, Dispatcher d)
{
	d.state.attachThread();
	atomicOp!"+="(openClients, 1);
	scope (exit)
	{
		atomicOp!"-="(openClients, 1);
		c.close();
	}
	auto r = LineReader(c);
	try
	{
		while (true)
		{
			auto line = r.readLine();
			if (line is null)
				break;
			if (!line.length)
				continue;
			auto resp = d.handleLine(line, "rpc") ~ "\n";
			c.writeAll(cast(const(ubyte)[]) resp);
		}
	}
	catch (Exception)
	{
	}
}

private void spawnServe(Connection c, Dispatcher d)
{
	auto t = new Thread({ serveConnection(c, d); });
	t.isDaemon = true;
	t.start();
}

version (Windows)
{
	import core.sys.windows.windef;
	import core.sys.windows.winbase : CloseHandle, ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe,
		FlushFileBuffers, GetLastError, INVALID_HANDLE_VALUE, ReadFile, WriteFile;
	import std.utf : toUTF16z;

	private enum : DWORD
	{
		PIPE_ACCESS_DUPLEX_ = 0x00000003,
		FILE_FLAG_FIRST_PIPE_INSTANCE_ = 0x00080000,
		PIPE_TYPE_BYTE_ = 0,
		PIPE_READMODE_BYTE_ = 0,
		PIPE_WAIT_ = 0,
		PIPE_REJECT_REMOTE_CLIENTS_ = 0x00000008,
		PIPE_UNLIMITED_INSTANCES_ = 255,
		ERROR_PIPE_CONNECTED_ = 535,
	}

	private final class ServerPipeConnection : Connection
	{
		HANDLE h;

		this(HANDLE h)
		{
			this.h = h;
		}

		void setReadTimeout(uint)
		{
		}

		void writeAll(const(ubyte)[] data)
		{
			while (data.length)
			{
				DWORD wrote;
				auto chunk = data.length > 65_536 ? 65_536 : data.length;
				if (!WriteFile(h, data.ptr, cast(DWORD) chunk, &wrote, null) || wrote == 0)
					throw new Exception("pipe write failed");
				data = data[wrote .. $];
			}
		}

		size_t readSome(ubyte[] buf)
		{
			DWORD got;
			if (!ReadFile(h, buf.ptr, cast(DWORD) buf.length, &got, null))
				return 0;
			return got;
		}

		void close()
		{
			if (h != INVALID_HANDLE_VALUE)
			{
				FlushFileBuffers(h);
				DisconnectNamedPipe(h);
				CloseHandle(h);
				h = INVALID_HANDLE_VALUE;
			}
		}
	}

	private HANDLE makePipe(wstring wname, bool first)
	{
		DWORD openMode = PIPE_ACCESS_DUPLEX_ | (first ? FILE_FLAG_FIRST_PIPE_INSTANCE_ : 0);
		DWORD pipeMode = PIPE_TYPE_BYTE_ | PIPE_READMODE_BYTE_ | PIPE_WAIT_ | PIPE_REJECT_REMOTE_CLIENTS_;
		return CreateNamedPipeW(wname.ptr, openMode, pipeMode, PIPE_UNLIMITED_INSTANCES_, 65_536, 65_536, 0, null);
	}

	void startIpc(string address, Dispatcher d)
	{
		import std.utf : toUTF16;

		auto wname = toUTF16(address ~ "\0");
		auto first = makePipe(wname, true);
		if (first == INVALID_HANDLE_VALUE)
			throw new AddressInUse("named pipe already owned: " ~ address);

		auto t = new Thread(() {
			d.state.attachThread();
			auto h = first;
			while (true)
			{
				auto ok = ConnectNamedPipe(h, null) || GetLastError() == ERROR_PIPE_CONNECTED_;
				if (ok)
				{
					spawnServe(new ServerPipeConnection(h), d);
				}
				else
				{
					CloseHandle(h);
				}
				h = makePipe(wname, false);
				if (h == INVALID_HANDLE_VALUE)
					break;
			}
		});
		t.isDaemon = true;
		t.start();
	}
}
else version (Posix)
{
	import std.file : exists, mkdirRecurse, remove;
	import std.path : dirName;
	import std.socket;

	private final class ServerSocketConnection : Connection
	{
		Socket s;

		this(Socket s)
		{
			this.s = s;
		}

		void setReadTimeout(uint)
		{
		}

		void writeAll(const(ubyte)[] data)
		{
			while (data.length)
			{
				auto n = s.send(data);
				if (n <= 0)
					throw new Exception("socket write failed");
				data = data[n .. $];
			}
		}

		size_t readSome(ubyte[] buf)
		{
			auto n = s.receive(buf);
			return n > 0 ? cast(size_t) n : 0;
		}

		void close()
		{
			if (s !is null)
			{
				try
					s.shutdown(SocketShutdown.BOTH);
				catch (Exception)
				{
				}
				try
					s.close();
				catch (Exception)
				{
				}
				s = null;
			}
		}
	}

	void startIpc(string address, Dispatcher d)
	{
		import arm.client.transport : addressInUse;

		if (addressInUse(address))
			throw new AddressInUse("unix socket already owned: " ~ address);
		try
			remove(address);
		catch (Exception)
		{
		}
		mkdirRecurse(dirName(address));
		auto listener = new Socket(AddressFamily.UNIX, SocketType.STREAM);
		listener.bind(new UnixAddress(address));
		listener.listen(64);
		auto t = new Thread(() {
			d.state.attachThread();
			while (true)
			{
				try
				{
					auto c = listener.accept();
					spawnServe(new ServerSocketConnection(c), d);
				}
				catch (Exception)
				{
					break;
				}
			}
		});
		t.isDaemon = true;
		t.start();
	}
}
