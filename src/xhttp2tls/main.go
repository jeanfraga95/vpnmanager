package main

import (
	"crypto/tls"
	"flag"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"syscall"
	"time"
)

// xhttp2-tls: frente TLS com ALPN h2 para o xhttp2 (que fala HTTP/1.1).
//
// O cliente XHTTP do Xray, quando TLS esta ativo, escolhe HTTP/2 por padrao.
// O binario xhttp2 nao negocia h2 no TLS, entao o app falha com
// "xhttp requires HTTP/2: http/1.1". Este helper sobe o xhttp2 em loopback
// (HTTP/1.1) e expoe TLS+HTTP/2 na porta publica, traduzindo h2 -> h1.
func main() {
	tlsPort := flag.String("tls-port", "", "endereco TLS publico (ex: 0.0.0.0:443)")
	plainPort := flag.String("plain-port", "", "endereco HTTP publico sem TLS (ex: 0.0.0.0:8080)")
	cert := flag.String("tls-cert", "", "certificado PEM")
	key := flag.String("tls-key", "", "chave PEM")
	backendPort := flag.String("backend-port", "", "porta loopback do xhttp2")
	to := flag.String("to", "22", "destino SSH")
	xhttp2Bin := flag.String("xhttp2-bin", "/etc/VPNManager/bin/xhttp2", "binario xhttp2")
	reorder := flag.Bool("reorder-uploads", true, "ordena uploads X-Http-Seq por X-Http-Sid")
	flag.Parse()

	if (*tlsPort == "") == (*plainPort == "") {
		log.Fatal("xhttp2-tls: informe exatamente um de --tls-port ou --plain-port")
	}
	if *tlsPort != "" && (*cert == "" || *key == "") {
		log.Fatal("xhttp2-tls: --tls-cert e --tls-key sao obrigatorios com --tls-port")
	}
	if *backendPort == "" {
		log.Fatal("xhttp2-tls: --backend-port e obrigatorio")
	}
	if _, err := os.Stat(*xhttp2Bin); err != nil {
		log.Fatalf("xhttp2-tls: binario ausente: %s", *xhttp2Bin)
	}

	backend := "127.0.0.1:" + *backendPort
	child := exec.Command(*xhttp2Bin, "--port", backend, "--to", *to)
	child.Stdout = os.Stdout
	child.Stderr = os.Stderr
	// Se este processo morrer por qualquer motivo, o kernel manda SIGTERM
	// no xhttp2 filho (evita deixar a porta interna presa no restart).
	child.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}
	if err := child.Start(); err != nil {
		log.Fatalf("xhttp2-tls: falha ao iniciar xhttp2: %v", err)
	}

	// Encerra o filho em SIGTERM/SIGINT para o systemd nao precisar
	// escalar para SIGKILL e deixar processo orfao.
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sigs
		_ = child.Process.Signal(syscall.SIGTERM)
		time.Sleep(300 * time.Millisecond)
		_ = child.Process.Kill()
		os.Exit(0)
	}()

	go func() {
		err := child.Wait()
		log.Printf("xhttp2-tls: xhttp2 terminou (%v); encerrando", err)
		os.Exit(1)
	}()

	// Espera o backend aceitar conexao antes de abrir a porta publica.
	deadline := time.Now().Add(3 * time.Second)
	for {
		c, err := net.DialTimeout("tcp", backend, 200*time.Millisecond)
		if err == nil {
			_ = c.Close()
			break
		}
		if time.Now().After(deadline) {
			_ = child.Process.Kill()
			log.Fatalf("xhttp2-tls: backend %s nao subiu: %v", backend, err)
		}
		time.Sleep(50 * time.Millisecond)
	}

	u, err := url.Parse("http://" + backend)
	if err != nil {
		log.Fatalf("xhttp2-tls: backend invalido: %v", err)
	}

	proxy := httputil.NewSingleHostReverseProxy(u)
	// XHTTP usa streaming bidirecional (SSE no download e POST continuo no
	// upload); -1 faz o proxy descarregar cada bloco imediatamente.
	proxy.FlushInterval = -1
	proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		log.Printf("xhttp2-tls: erro encaminhando %s: %v", r.URL.Path, err)
		w.WriteHeader(http.StatusBadGateway)
	}

	var handler http.Handler = proxy
	if *reorder {
		handler = newReorderUploads(proxy)
	}

	addr := *plainPort
	if *tlsPort != "" {
		addr = *tlsPort
	}
	srv := &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
	}
	if *tlsPort != "" {
		srv.TLSConfig = &tls.Config{
			MinVersion: tls.VersionTLS12,
			NextProtos: []string{"h2", "http/1.1"},
		}
		log.Printf("xhttp2-tls: TLS/HTTP2 em %s -> %s (xhttp2 HTTP/1.1, reorder=%v)", *tlsPort, backend, *reorder)
		log.Fatal(srv.ListenAndServeTLS(*cert, *key))
	}
	log.Printf("xhttp2-tls: HTTP em %s -> %s (xhttp2 HTTP/1.1, reorder=%v)", *plainPort, backend, *reorder)
	log.Fatal(srv.ListenAndServe())
}
