package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"math"
	"net"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

type exitMarker struct {
	id            int
	outcome, line string
	at            time.Time
}
type result struct {
	Kind      string   `json:"case"`
	Clients   int      `json:"clients"`
	Streams   []sample `json:"streams"`
	Greetings []sample `json:"greetings"`
	Duration  int64    `json:"duration_ns,omitempty"`
	Peak      int64    `json:"peak_kib"`
	Err       string   `json:"error,omitempty"`
}

func (p *probe) ready(ctx context.Context) error {
	deadline := time.Now().Add(12 * time.Second)
	for {
		_, err := p.do(call{method: "server/discover"})
		if err == nil {
			break
		}
		if !errors.Is(err, syscall.ECONNREFUSED) || time.Now().After(deadline) {
			return fmt.Errorf("discovery: %w", err)
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(10 * time.Millisecond):
		}
	}
	for _, c := range []call{{method: "tools/list"}, {tool: "greet"}, {tool: "progress", count: 4, pause: 15}} {
		s, err := p.do(c)
		if err != nil {
			return err
		}
		if c.tool == "progress" && s.Events[3]-s.Events[0] < int64(15*time.Millisecond) {
			return errors.New("progress delivered only as a batch")
		}
	}
	return nil
}

func (p *probe) burst(r *result, total int) error {
	var wg sync.WaitGroup
	errs := make([]error, total)
	r.Streams = make([]sample, total)
	var ready sync.WaitGroup
	start := make(chan struct{})
	for j := 0; j < r.Clients; j++ {
		wg.Add(1)
		ready.Add(1)
		go func(worker int) {
			defer wg.Done()
			ready.Done()
			<-start
			for i := worker; i < total; i += r.Clients {
				r.Streams[i], errs[i] = p.do(call{tool: "progress", count: 64})
			}
		}(j)
	}
	ready.Wait()
	begin := time.Now()
	close(start)
	wg.Wait()
	r.Duration = time.Since(begin).Nanoseconds()
	return errors.Join(errs...)
}

func (p *probe) mixed(r *result, n, ticks int) error {
	var wg sync.WaitGroup
	started := make(chan struct{}, r.Clients)
	r.Streams = make([]sample, r.Clients)
	r.Greetings = make([]sample, n)
	errs := make([]error, r.Clients+n)
	for i := 0; i < r.Clients; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			r.Streams[i], errs[i] = p.do(call{tool: "progress", count: ticks, pause: 20, started: started})
		}(i)
	}
	timer := time.NewTimer(4 * time.Second)
	defer timer.Stop()
	for i := 0; i < r.Clients; i++ {
		select {
		case <-started:
		case <-timer.C:
			wg.Wait()
			return errors.Join(errors.New("streams not ready"), errors.Join(errs...))
		}
	}
	start := time.Now().Add(50 * time.Millisecond)
	for i := 0; i < n; i++ {
		when := start.Add(time.Duration(i) * 10 * time.Millisecond)
		time.Sleep(time.Until(when))
		wg.Add(1)
		go func(i int, scheduled time.Time) {
			defer wg.Done()
			s, err := p.do(call{tool: "greet"})
			s.Schedule = scheduled.Sub(p.start).Nanoseconds()
			r.Greetings[i], errs[i+r.Clients] = s, err
		}(i, when)
	}
	wg.Wait()
	if err := errors.Join(errs...); err != nil {
		return err
	}
	var opened, finished int64 = 0, math.MaxInt64
	for _, s := range r.Streams {
		opened = max(opened, s.Start+s.Events[0])
		finished = min(finished, s.Start+s.Events[len(s.Events)-1])
	}
	for _, g := range r.Greetings {
		if g.Start <= opened || g.Start+g.End >= finished {
			return errors.New("greeting did not overlap every requested stream")
		}
	}
	return nil
}

func (p *probe) bench(r *result, smoke bool) error {
	choose := func(short, full int) int {
		if smoke {
			return short
		}
		return full
	}
	switch r.Kind {
	case "verify":
		s, e := p.do(call{tool: "progress", count: 11, pause: 20})
		if e != nil {
			return e
		}
		r.Streams = append(r.Streams, s)
		// Do not hide a natural finish behind a disconnect measurement.
		stopped, e := p.do(call{tool: "progress", count: 101, pause: 20, trial: 1})
		if e != nil {
			return e
		}
		r.Streams = append(r.Streams, stopped)
		g, e := p.do(call{tool: "greet"})
		r.Greetings = append(r.Greetings, g)
		return e
	case "burst":
		return p.burst(r, choose(32, 192))
	case "mixed":
		return p.mixed(r, choose(12, 160), choose(26, 141))
	case "paced", "cancel":
		iterations := choose(2, 24)
		for i := 1; i <= iterations; i++ {
			c := call{tool: "progress", count: 11, pause: 20}
			if r.Kind == "cancel" {
				c.trial = i
				c.count = 101
			}
			s, err := p.do(c)
			r.Streams = append(r.Streams, s)
			if err != nil {
				return fmt.Errorf("iteration %d: %w", i, err)
			}
			if r.Kind == "cancel" {
				g, err := p.do(call{tool: "greet"})
				r.Greetings = append(r.Greetings, g)
				if err != nil {
					return fmt.Errorf("after close %d: %w", i, err)
				}
			}
		}
		return nil
	default:
		return errors.New("unknown case")
	}
}

func run(ctx context.Context, server []string, r *result, smoke bool) (ret error) {
	sock, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	address := sock.Addr().String()
	port := strconv.Itoa(sock.Addr().(*net.TCPAddr).Port)
	sock.Close()
	proc := exec.CommandContext(ctx, server[0], append(server[1:], port)...)
	proc.Stderr = os.Stderr
	exits := make(chan exitMarker, 128)
	out, err := proc.StdoutPipe()
	if err != nil {
		return err
	}
	if err = proc.Start(); err != nil {
		return err
	}
	var readErr error
	go func() {
		defer close(exits)
		scan := bufio.NewScanner(out)
		for scan.Scan() {
			at := time.Now()
			line := scan.Text()
			if !strings.HasPrefix(line, "exit ") {
				continue
			}
			x := exitMarker{at: at, line: line}
			fmt.Sscanf(line, "exit %d %s", &x.id, &x.outcome)
			exits <- x
		}
		readErr = scan.Err()
	}()
	defer func() {
		// A newly spawned server owns no descendant processes.
		proc.Process.Signal(syscall.SIGTERM)
		kill := time.AfterFunc(3*time.Second, func() { proc.Process.Kill() })
		// Wait closes StdoutPipe. Drain it first so a late acknowledgement
		// cannot be lost, even if the channel filled during shutdown.
		for range exits {
			if ret == nil {
				ret = errors.New("unexpected extra exit acknowledgement")
			}
		}
		if readErr != nil && ret == nil {
			ret = fmt.Errorf("read exit markers: %w", readErr)
		}
		proc.Wait()
		kill.Stop()
		if proc.ProcessState != nil {
			r.Peak = proc.ProcessState.SysUsage().(*syscall.Rusage).Maxrss
			if runtime.GOOS == "darwin" {
				r.Peak /= 1024
			}
			status := proc.ProcessState.Sys().(syscall.WaitStatus)
			if ret == nil && !proc.ProcessState.Success() && (!status.Signaled() || status.Signal() != syscall.SIGTERM) {
				ret = fmt.Errorf("abnormal server exit %v", status)
			}
		}
	}()
	client := &http.Client{Timeout: 12 * time.Second, Transport: &http.Transport{DisableKeepAlives: true, DisableCompression: true},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	p := probe{url: "http://" + address + "/mcp", client: client, start: time.Now(), exits: exits}
	if err = p.ready(ctx); err != nil {
		return fmt.Errorf("startup: %w", err)
	}
	return p.bench(r, smoke)
}

func main() {
	var r result
	flag.StringVar(&r.Kind, "case", "verify", "verify, paced, burst, mixed, cancel")
	flag.IntVar(&r.Clients, "clients", 1, "number of streaming connections")
	smoke := flag.Bool("smoke", false, "short run for validation")
	flag.Parse()
	if flag.NArg() == 0 || r.Clients < 0 || r.Clients > 32 || r.Kind == "burst" && r.Clients == 0 {
		flag.Usage()
		os.Exit(2)
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if err := run(ctx, flag.Args(), &r, *smoke); err != nil {
		r.Err = err.Error()
		if len(r.Err) > 1800 {
			r.Err = r.Err[:1800]
		}
	}
	if err := json.NewEncoder(os.Stdout).Encode(r); err != nil {
		panic(err)
	}
	if r.Err != "" {
		os.Exit(1)
	}
}
