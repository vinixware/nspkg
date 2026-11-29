// retrieval event boundaries follow pacman be_sync.c and dload.c.
// SPDX-License-Identifier: GPL-2.0-or-later
module engine

pub enum RetrievalEventKind {
	database_missing
	db_retrieve_start
	db_retrieve_done
	db_retrieve_failed
	pkg_retrieve_start
	pkg_retrieve_done
	pkg_retrieve_failed
}

pub struct RetrievalEvent {
pub:
	kind       RetrievalEventKind
	database   string
	packages   int
	total_size i64
}

pub type RetrievalCallback = fn (voidptr, RetrievalEvent)

pub fn (mut handle Handle) set_retrieval_callback(callback RetrievalCallback, context voidptr) ! {
	handle.check()!
	handle.retrieval_callback = callback
	handle.retrieval_context = context
}

fn (handle &Handle) retrieval_event(event RetrievalEvent) {
	if voidptr(handle.retrieval_callback) != unsafe { nil } {
		handle.retrieval_callback(handle.retrieval_context, event)
	}
}

fn (mut handle Handle) begin_retrieval() ! {
	handle.check()!
	if handle.retrieval_active || handle.download_active {
		return handle.fail(.trans_not_null, 'retrieval is active')
	}
	handle.retrieval_active = true
}
