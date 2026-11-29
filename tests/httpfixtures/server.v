module httpfixtures

import net
import os
import sync
import time

pub struct Request {
pub:
	path    string
	headers map[string]string
}

pub struct Response {
pub:
	status   int = 200
	body     string
	headers  map[string]string
	length   int = -1
	chunked  bool
	delay_ms int
}

pub type Handler = fn (voidptr, Request) Response

pub struct ProxyEnvironment {
	upper     string
	lower     string
	has_upper bool
	has_lower bool
}

pub fn local_only() !ProxyEnvironment {
	upper := os.getenv_opt('NO_PROXY')
	lower := os.getenv_opt('no_proxy')
	saved := ProxyEnvironment{ upper: upper or { '' }, lower: lower or { '' }, has_upper: upper != none, has_lower: lower != none }
	check_environment(os.setenv('NO_PROXY', '*', true))!
	if os.setenv('no_proxy', '*', true) != 0 {
		problem := os.last_error()
		saved.restore() or { eprintln(err) }
		return problem
	}
	return saved
}

fn check_environment(status int) ! {
	if status != 0 { return os.last_error() }
}

pub fn (saved ProxyEnvironment) restore() ! {
	if saved.has_upper {
		check_environment(os.setenv('NO_PROXY', saved.upper, true))!
	} else {
		check_environment(os.unsetenv('NO_PROXY'))!
	}
	if saved.has_lower {
		check_environment(os.setenv('no_proxy', saved.lower, true))!
	} else {
		check_environment(os.unsetenv('no_proxy'))!
	}
}

pub struct Server {
pub:
	url string
mut:
	listener       &net.TcpListener
	handler        Handler
	context        voidptr
	mutex          &sync.Mutex = sync.new_mutex()
	stopped        bool
	thread         thread
	requests       []Request
	active         int
	maximum_active int
}

pub fn start(handler Handler, context voidptr) !&Server {
	mut listener := net.listen_tcp(.ip, '127.0.0.1:0', net.ListenOptions{})!
	listener.set_accept_timeout(50 * time.millisecond)
	mut server := &Server{ listener: listener, handler: handler, context: context, url: 'http://${listener.addr()!}' }
	server.thread = spawn server.run()
	return server
}

pub fn (mut server Server) snapshot() []Request {
	server.mutex.@lock()
	defer { server.mutex.unlock() }
	return server.requests.clone()
}

pub fn (mut server Server) peak() int {
	server.mutex.@lock()
	defer { server.mutex.unlock() }
	return server.maximum_active
}

pub fn (mut server Server) close() ! {
	server.mutex.@lock()
	server.stopped = true
	server.mutex.unlock()
	server.thread.wait()
	server.listener.close()!
}

fn (mut server Server) run() {
	mut workers := []thread{}
	for {
		server.mutex.@lock()
		stopped := server.stopped
		server.mutex.unlock()
		if stopped { break }
		mut connection := server.listener.accept() or { continue }
		workers << spawn server.serve(mut connection)
	}
	workers.wait()
}

fn (mut server Server) serve(mut connection net.TcpConn) {
	defer { connection.close() or { eprintln(err) } }
	connection.set_read_timeout(5 * time.second)
	connection.set_write_timeout(5 * time.second)
	mut data := []u8{}
	mut buffer := []u8{len: 1024}
	for data.len < 16384 {
		n := connection.read(mut buffer) or { return }
		data << buffer[..n]
		if data.bytestr().contains('\r\n\r\n') { break }
	}
	lines := data.bytestr().split('\r\n')
	if lines.len == 0 { return }
	parts := lines[0].split(' ')
	if parts.len < 2 { return }
	mut headers := map[string]string{}
	for line in lines[1..] {
		colon := line.index(':') or { continue }
		headers[line[..colon].to_lower()] = line[colon + 1..].trim_space()
	}
	request := Request{ path: parts[1], headers: headers }
	server.mutex.@lock()
	server.requests << request
	server.active++
	if server.active > server.maximum_active { server.maximum_active = server.active }
	server.mutex.unlock()
	defer {
		server.mutex.@lock()
		server.active--
		server.mutex.unlock()
	}
	response := server.handler(server.context, request)
	if response.delay_ms > 0 { time.sleep(response.delay_ms * time.millisecond) }
	mut text := 'HTTP/1.1 ${response.status} Fixture\r\nConnection: close\r\n'
	for key, value in response.headers { text += '${key}: ${value}\r\n' }
	if response.chunked {
		text += 'Transfer-Encoding: chunked\r\n'
	} else {
		text += 'Content-Length: ${if response.length < 0 {
			response.body.len
		} else {
			response.length
		}}\r\n'
	}
	text += '\r\n'
	if response.chunked {
		text += '${response.body.len:x}\r\n${response.body}\r\n0\r\n\r\n'
	} else {
		text += response.body
	}
	mut position := 0
	for position < text.len {
		n := connection.write(text[position..].bytes()) or { return }
		if n == 0 { return }
		position += n
	}
}
