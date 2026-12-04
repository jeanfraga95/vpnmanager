package main

import (
	"bytes"
	"io"
	"log"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// O app novo (v4.6.5+) manda o upload SSH em varios POSTs paralelos, cada um
// com um "X-Http-Seq" por sessao (X-Http-Sid). O xhttp2 escreve no SSH na
// ordem em que os POSTs chegam; quando o seq 1 (KEXINIT) chega antes do seq 0
// (banner), o sshd recebe binario antes do banner e derruba a sessao
// ("invalid protocol(kex): 3" no app). Este middleware serializa os uploads
// por sid, respeitando o seq, antes de repassar pro xhttp2.
//
// Download/SSE e o protocolo de referencia (X-Session-ID) passam direto.

const (
	maxUploadBody   = 8 << 20 // 8 MiB (pacotes SSH sao bem menores)
	uploadSeqWait   = 10 * time.Second
	sidIdleTTL      = 10 * time.Minute
	sidJanitorEvery = time.Minute
)

type sidOrder struct {
	mu       sync.Mutex
	cond     *sync.Cond
	next     uint64
	inFlight bool
	waiting  int
	refs     int
	lastUsed time.Time
}

type reorderUploads struct {
	next http.Handler
	mu   sync.Mutex
	sids map[string]*sidOrder
}

func newReorderUploads(next http.Handler) *reorderUploads {
	r := &reorderUploads{next: next, sids: make(map[string]*sidOrder)}
	go r.janitor()
	return r
}

func (r *reorderUploads) acquire(sid string) *sidOrder {
	r.mu.Lock()
	st := r.sids[sid]
	if st == nil {
		st = &sidOrder{lastUsed: time.Now()}
		st.cond = sync.NewCond(&st.mu)
		r.sids[sid] = st
	}
	st.refs++
	r.mu.Unlock()
	return st
}

func (r *reorderUploads) release(st *sidOrder) {
	r.mu.Lock()
	st.refs--
	r.mu.Unlock()
}

func (r *reorderUploads) janitor() {
	t := time.NewTicker(sidJanitorEvery)
	defer t.Stop()
	for range t.C {
		cutoff := time.Now().Add(-sidIdleTTL)
		r.mu.Lock()
		for sid, st := range r.sids {
			if st.refs != 0 {
				continue
			}
			st.mu.Lock()
			idle := !st.inFlight && st.waiting == 0 && st.lastUsed.Before(cutoff)
			st.mu.Unlock()
			if idle {
				delete(r.sids, sid)
			}
		}
		r.mu.Unlock()
	}
}

func (r *reorderUploads) ServeHTTP(w http.ResponseWriter, req *http.Request) {
	sid := req.Header.Get("X-Http-Sid")
	mode := req.Header.Get("X-Http-Mode")
	seqStr := strings.TrimSpace(req.Header.Get("X-Http-Seq"))

	// So os uploads do app (X-Http-Sid + X-Http-Mode: upload + X-Http-Seq)
	// precisam de ordenacao. Download/SSE e X-Session-ID seguem direto.
	if sid == "" || !strings.EqualFold(mode, "upload") || seqStr == "" {
		r.next.ServeHTTP(w, req)
		return
	}
	seq, err := strconv.ParseUint(seqStr, 10, 64)
	if err != nil {
		r.next.ServeHTTP(w, req)
		return
	}

	// Le o corpo agora (pacotes pequenos, Content-Length definido pelo app)
	// para poder segurar a requisicao sem travar o fluxo HTTP/2 do cliente.
	if req.ContentLength > maxUploadBody {
		http.Error(w, "upload too large", http.StatusRequestEntityTooLarge)
		return
	}
	body, err := io.ReadAll(io.LimitReader(req.Body, maxUploadBody+1))
	if err != nil {
		http.Error(w, "upload read error", http.StatusBadRequest)
		return
	}
	if len(body) > maxUploadBody {
		http.Error(w, "upload too large", http.StatusRequestEntityTooLarge)
		return
	}
	_ = req.Body.Close()
	req.Body = io.NopCloser(bytes.NewReader(body))
	req.ContentLength = int64(len(body))
	req.TransferEncoding = nil
	req.Header.Set("Content-Length", strconv.Itoa(len(body)))

	st := r.acquire(sid)
	defer r.release(st)

	st.mu.Lock()
	st.waiting++
	st.lastUsed = time.Now()
	defer func() {
		st.waiting--
		st.lastUsed = time.Now()
		st.mu.Unlock()
	}()

	deadline := time.Now().Add(uploadSeqWait)
	stop := make(chan struct{})
	defer close(stop)
	// Acorda o Cond se o cliente cair ou o prazo estourar.
	go func() {
		select {
		case <-req.Context().Done():
		case <-time.After(time.Until(deadline)):
		case <-stop:
			return
		}
		st.mu.Lock()
		st.cond.Broadcast()
		st.mu.Unlock()
	}()

	for {
		if err := req.Context().Err(); err != nil {
			return
		}
		if seq < st.next {
			// Reenvio/duplicado: ja foi encaminhado.
			w.WriteHeader(http.StatusOK)
			return
		}
		if seq == st.next && !st.inFlight {
			st.inFlight = true
			// Encaminha sem segurar o mutex (download/outros sids continuam).
			st.mu.Unlock()
			r.next.ServeHTTP(w, req)
			st.mu.Lock()
			st.inFlight = false
			if seq >= st.next {
				st.next = seq + 1
			}
			st.lastUsed = time.Now()
			st.cond.Broadcast()
			return
		}
		if time.Now().After(deadline) {
			log.Printf("xhttp2-tls: upload sid=%s seq=%d timeout (proximo %d)", sid, seq, st.next)
			http.Error(w, "upload sequence timeout", http.StatusConflict)
			return
		}
		st.cond.Wait()
	}
}
