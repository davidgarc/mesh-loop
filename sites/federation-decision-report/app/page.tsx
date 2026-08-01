const spikeCards = [
  {
    number: "01",
    status: "Blocked",
    tone: "blocked",
    title: "Independent roots, direct ambient",
    question: "Can exchanging public roots preserve the B01 workload identity directly into B02?",
    result:
      "No. Without the foreign root, outer HBONE failed with UnknownIssuer. With both public roots delivered, it advanced to an exact SPIFFE URI SAN mismatch.",
    proof: "Root exchange worked; foreign trust-domain representation did not.",
    href: "#spike-1",
  },
  {
    number: "02",
    status: "Proven",
    tone: "proven",
    title: "Explicit gateway federation",
    question: "Can B02 authorize an exact B01 gateway identity at a terminated mTLS boundary?",
    result:
      "Yes. Missing root failed, no grant denied, the exact gateway succeeded, and a trusted impostor identity was denied.",
    proof: "B02 reached; identity translation was explicit and observable.",
    href: "#spike-2",
  },
  {
    number: "03",
    status: "Blocked",
    tone: "blocked",
    title: "Shared root, distinct trust domains",
    question: "Does one common root make different SPIFFE trust-domain names interoperable?",
    result:
      "No. The common root removed UnknownIssuer, but ztunnel still rejected B01-versus-B02 URI SANs. A same-domain control succeeded with NCA02 unchanged.",
    proof: "The URI trust domain—not the intermediate issuer—was decisive.",
    href: "#spike-3",
  },
];

const comparisonRows = [
  ["In-domain ambient", "One domain root; separate intermediates allowed", "One name", "Pass", "Original workload"],
  ["Shared root / different names", "Common root; NCA01 + NCA02", "B01 ≠ B02", "Fail", "None—outer HBONE stops"],
  ["Independent roots / direct", "Separate roots and issuers", "B01 ≠ B02", "Fail", "None—outer HBONE stops"],
  ["Independent roots / gateway", "Separate roots; listener-local bundles", "B01 ≠ B02", "Pass", "Gateway at boundary"],
];

function StatusPill({ tone, children }: { tone: string; children: React.ReactNode }) {
  return <span className={`status status--${tone}`}>{children}</span>;
}

function FlowNode({ eyebrow, title, detail }: { eyebrow: string; title: string; detail: string }) {
  return (
    <div className="flow-node">
      <span>{eyebrow}</span>
      <strong>{title}</strong>
      <small>{detail}</small>
    </div>
  );
}

export default function Home() {
  return (
    <>
      <a className="skip-link" href="#main">Skip to the decision</a>

      <header className="site-header">
        <a className="wordmark" href="#top" aria-label="Mesh Loop federation decision home">
          <span className="wordmark-mark" aria-hidden="true">ML</span>
          <span>Mesh Loop</span>
        </a>
        <nav aria-label="Report sections">
          <a href="#spikes">Spikes</a>
          <a href="#comparison">Compare</a>
          <a href="#decision">Decide</a>
          <a href="#evidence">Evidence</a>
        </nav>
      </header>

      <main id="main">
        <section className="hero" id="top" aria-labelledby="hero-title">
          <div className="hero-grid" aria-hidden="true" />
          <div className="hero-content page-shell">
            <div className="eyebrow-row">
              <p className="kicker">Federation decision · 3 live spikes</p>
              <span className="date-tag">Evidence locked · Jul 31, 2026</span>
            </div>
            <h1 id="hero-title">Keep the meshes separate.<br /><em>Federate at an explicit gateway.</em></h1>
            <p className="hero-summary">
              Direct Istio ambient does not preserve an original workload identity across two distinct SPIFFE trust domains—even when both domains share a root. A terminated gateway-to-gateway boundary is the only path proven live.
            </p>
            <div className="hero-actions">
              <a className="button button--primary" href="#decision">Make the decision</a>
              <a className="button button--quiet" href="#spikes">See the proof</a>
            </div>
            <ul className="signal-row" aria-label="Report status">
              <li><span>03</span> live spikes</li>
              <li><span>1.30.3</span> Istio ambient</li>
              <li><span>34/34</span> final assertions</li>
            </ul>
          </div>
        </section>

        <section className="page-shell fast-read" aria-labelledby="fast-read-title">
          <div>
            <p className="section-label">60-second read</p>
            <h2 id="fast-read-title">The outcome</h2>
          </div>
          <div className="verdict-card">
            <span className="verdict-icon" aria-hidden="true">✓</span>
            <div>
              <strong>Use ambient inside each business domain.</strong>
              <p>One root hierarchy and one trust-domain name per domain; separate intermediates are compatible.</p>
            </div>
          </div>
          <div className="verdict-card">
            <span className="verdict-icon" aria-hidden="true">✓</span>
            <div>
              <strong>Use an explicit gateway between domains.</strong>
              <p>B02 authorizes the B01 gateway, then traffic enters B02 under the B02 ingress identity.</p>
            </div>
          </div>
          <div className="verdict-card verdict-card--warning">
            <span className="verdict-icon" aria-hidden="true">!</span>
            <div>
              <strong>Choose the attribution level.</strong>
              <p>Gateway identity is proven. Exact original-workload attribution needs a separately proven signed assertion.</p>
            </div>
          </div>
        </section>

        <section className="identity-band" aria-labelledby="identity-title">
          <div className="page-shell identity-grid">
            <div>
              <p className="section-label section-label--light">Keep these separate</p>
              <h2 id="identity-title">Three layers, three meanings</h2>
            </div>
            <article>
              <span className="identity-number">A</span>
              <h3>Root CA</h3>
              <p>Validates an X.509 chain. A common root does not make two SPIFFE namespaces equal.</p>
            </article>
            <article>
              <span className="identity-number">B</span>
              <h3>Intermediate issuer</h3>
              <p>Signs local leaves. Different intermediates can safely issue inside one trust domain.</p>
            </article>
            <article>
              <span className="identity-number">C</span>
              <h3>SPIFFE trust domain</h3>
              <p>The URI identity namespace. B01 and B02 remain different even when a root is reused.</p>
            </article>
          </div>
        </section>

        <section className="section page-shell" id="spikes" aria-labelledby="spikes-title">
          <div className="section-heading">
            <div>
              <p className="section-label">What the runtime proved</p>
              <h2 id="spikes-title">Three spikes. One viable boundary.</h2>
            </div>
            <p>Each result includes negative and positive evidence—not configuration-only inference.</p>
          </div>
          <div className="spike-grid">
            {spikeCards.map((spike) => (
              <article className={`spike-card spike-card--${spike.tone}`} key={spike.number}>
                <div className="spike-card-top">
                  <span className="spike-number">{spike.number}</span>
                  <StatusPill tone={spike.tone}>{spike.status}</StatusPill>
                </div>
                <h3>{spike.title}</h3>
                <p className="spike-question">{spike.question}</p>
                <p>{spike.result}</p>
                <div className="proof-line"><span aria-hidden="true">→</span>{spike.proof}</div>
                <a href={spike.href}>Read the evidence <span aria-hidden="true">↓</span></a>
              </article>
            ))}
          </div>
        </section>

        <section className="section section--tinted" id="comparison" aria-labelledby="comparison-title">
          <div className="page-shell">
            <div className="section-heading">
              <div>
                <p className="section-label">Compact comparison</p>
                <h2 id="comparison-title">Chain trust is not identity equality</h2>
              </div>
              <p>Swipe the table on a phone. The deciding column is the identity B02 can actually enforce.</p>
            </div>
            <div className="table-wrap" tabIndex={0} role="region" aria-label="Federation topology comparison table">
              <table>
                <thead>
                  <tr>
                    <th>Topology</th>
                    <th>PKI</th>
                    <th>Trust domains</th>
                    <th>Runtime</th>
                    <th>B02 enforcement identity</th>
                  </tr>
                </thead>
                <tbody>
                  {comparisonRows.map((row) => (
                    <tr key={row[0]}>
                      {row.map((cell, index) => (
                        index === 0 ? <th scope="row" key={cell}>{cell}</th> : <td key={cell}>{cell}</td>
                      ))}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </section>

        <section className="section page-shell flows" aria-labelledby="flows-title">
          <div className="section-heading">
            <div>
              <p className="section-label">Identity flows</p>
              <h2 id="flows-title">Where identity changes—and where it does not</h2>
            </div>
          </div>

          <article className="flow-panel flow-panel--blocked">
            <div className="flow-copy">
              <StatusPill tone="blocked">Direct ambient · blocked</StatusPill>
              <h3>Common chain, different URI</h3>
              <p>B01 expects a B01-domain gateway identity. B02 presents its correct B02-domain identity. ztunnel rejects the mismatch before B02 is reached.</p>
            </div>
            <div className="flow-track" aria-label="Direct ambient blocked flow">
              <FlowNode eyebrow="B01" title="Caller ztunnel" detail="expects b01…/gateway" />
              <div className="flow-link flow-link--broken"><span>outer HBONE</span><b aria-hidden="true">×</b></div>
              <FlowNode eyebrow="B02" title="East-west gateway" detail="presents b02…/gateway" />
            </div>
          </article>

          <article className="flow-panel flow-panel--proven">
            <div className="flow-copy">
              <StatusPill tone="proven">Gateway boundary · proven</StatusPill>
              <h3>Two authenticated segments</h3>
              <p>The gateway boundary is explicit: B02 first authorizes the B01 gateway. After termination, B02 ambient sees the B02 ingress identity.</p>
            </div>
            <div className="flow-track flow-track--long" aria-label="Gateway federation proven flow">
              <FlowNode eyebrow="B01" title="Workload" detail="original caller" />
              <div className="flow-link"><span>local mesh</span></div>
              <FlowNode eyebrow="B01" title="Egress" detail="B01 gateway ID" />
              <div className="flow-link flow-link--accent"><span>cross-domain mTLS</span></div>
              <FlowNode eyebrow="B02" title="Ingress" detail="B02 gateway ID" />
              <div className="flow-link"><span>local HBONE</span></div>
              <FlowNode eyebrow="B02" title="Service" detail="sees B02 ingress" />
            </div>
          </article>
        </section>

        <section className="section decision-section" id="decision" aria-labelledby="decision-title">
          <div className="page-shell">
            <div className="decision-intro">
              <p className="section-label section-label--light">Owner decision</p>
              <h2 id="decision-title">What must B02 authorize?</h2>
              <p>Pick the first statement that is true. The answer determines the architecture.</p>
            </div>
            <div className="option-grid">
              <article className="option-card option-card--recommended">
                <div className="option-top"><span>Option 1</span><StatusPill tone="proven">Recommended</StatusPill></div>
                <h3>“The trusted B01 federation gateway may call this B02 service.”</h3>
                <p>Use the proven gateway-to-gateway mTLS boundary. This is the smallest coherent, revocable design.</p>
                <ul>
                  <li>Exact B01 gateway SAN allow at B02 ingress</li>
                  <li>Exact B02 ingress identity allow at the service</li>
                  <li>No foreign root added to general ztunnel trust</li>
                </ul>
              </article>
              <article className="option-card">
                <div className="option-top"><span>Option 2</span><StatusPill tone="pending">Needs proof</StatusPill></div>
                <h3>“This exact B01 workload may call this B02 service.”</h3>
                <p>Keep gateway mTLS, then add a workload-attested, short-lived signed assertion verified by B02.</p>
                <ul>
                  <li>B01 broker derives subject from local mesh identity</li>
                  <li>B02 validates issuer, audience, scope and target</li>
                  <li>Replay protection requires a narrow verifier</li>
                </ul>
              </article>
              <article className="option-card">
                <div className="option-top"><span>Option 3</span><StatusPill tone="blocked">Different platform</StatusPill></div>
                <h3>“The original B01 workload must remain B02’s L4 mTLS peer.”</h3>
                <p>Authorize a separate data-plane evaluation. Current ambient cannot meet this semantic requirement.</p>
                <ul>
                  <li>Prove foreign domain-to-bundle selection</li>
                  <li>Prove original principal at B02 enforcement</li>
                  <li>Do not assume a sidecar path works</li>
                </ul>
              </article>
            </div>

            <div className="checklist" aria-labelledby="checklist-title">
              <div>
                <p className="section-label section-label--light">Decision checklist</p>
                <h3 id="checklist-title">Before implementation resumes</h3>
              </div>
              <ol>
                <li><span>1</span><p><strong>Name the principal.</strong> Gateway, delegated workload, or original L4 workload?</p></li>
                <li><span>2</span><p><strong>Use the matching claim.</strong> Never label gateway identity as workload authorization.</p></li>
                <li><span>3</span><p><strong>Prove before portal.</strong> Run all negative and positive states in the selected architecture.</p></li>
                <li><span>4</span><p><strong>Keep the safe baseline.</strong> No aliases, pooled bundles, shared B01/B02 root, or hidden re-origination.</p></li>
              </ol>
            </div>
          </div>
        </section>

        <section className="section page-shell evidence" id="evidence" aria-labelledby="evidence-title">
          <div className="section-heading">
            <div>
              <p className="section-label">Evidence and boundaries</p>
              <h2 id="evidence-title">What was observed—and what was not</h2>
            </div>
            <p>All live fixtures were disposable. The main B01/B02 safe baseline remained distinct and ungranted.</p>
          </div>

          <div className="evidence-grid">
            <article id="spike-1">
              <span className="evidence-index">Spike 01</span>
              <h3>Independent roots</h3>
              <dl>
                <div><dt>No B02 root</dt><dd><code>UnknownIssuer</code></dd></div>
                <div><dt>Roots exchanged</dt><dd>Exact gateway SAN mismatch</dd></div>
                <div><dt>B02 reached</dt><dd>No</dd></div>
              </dl>
              <details>
                <summary>Limitation</summary>
                <p>The distinct-domain path stopped at outer HBONE. The destination trust-domain constraint is source-verified, not live-bypassed.</p>
              </details>
            </article>
            <article id="spike-2">
              <span className="evidence-index">Spike 02</span>
              <h3>Gateway federation</h3>
              <dl>
                <div><dt>No B01 root</dt><dd><code>503</code></dd></div>
                <div><dt>No B02 grant</dt><dd><code>403</code></dd></div>
                <div><dt>Exact gateway</dt><dd><code>200</code> + B02 proof</dd></div>
                <div><dt>Wrong gateway SAN</dt><dd><code>403</code></dd></div>
              </dl>
              <details>
                <summary>Limitation</summary>
                <p>The signed workload-assertion path was designed but not live-proven. A hand-signed token would not prove attestation.</p>
              </details>
            </article>
            <article id="spike-3">
              <span className="evidence-index">Spike 03</span>
              <h3>Shared root control</h3>
              <dl>
                <div><dt>Distinct names</dt><dd>Exit 56, exact SAN mismatch</dd></div>
                <div><dt>Same name / NCA02</dt><dd>Exit 0 + B02 proof</dd></div>
                <div><dt>Exact caller</dt><dd>Allowed</dd></div>
                <div><dt>Sibling caller</dt><dd>Denied</dd></div>
              </dl>
              <details>
                <summary>Root fingerprint</summary>
                <p className="fingerprint"><code>6A:15:9E:44:98:D2:73:47:E4:0C:A9:84:BA:AF:A5:F6:DD:B0:EF:83:2F:E3:82:87:59:F8:3A:F3:8A:A9:5E:D0</code></p>
              </details>
            </article>
          </div>

          <div className="standards-note">
            <div>
              <p className="section-label">Standards correction</p>
              <h3>Different trust domains do not mathematically require different roots.</h3>
            </div>
            <p>SPIFFE permits—but strongly discourages—reusing keys across trust domains. Domain-aware validators must still preserve the trust-domain-to-bundle binding and check the URI authority. The earlier broad “different domain means different root” explanation needed correction; the live Istio conclusions did not.</p>
          </div>

          <div className="source-links" aria-label="Authoritative sources">
            <p>Authoritative sources</p>
            <a href="https://github.com/spiffe/spiffe/blob/main/standards/SPIFFE-ID.md#2-spiffe-identity" target="_blank" rel="noreferrer">SPIFFE ID specification <span aria-hidden="true">↗</span></a>
            <a href="https://spiffe.io/docs/latest/spiffe-specs/spiffe_trust_domain_and_bundle/" target="_blank" rel="noreferrer">Trust Domain &amp; Bundle <span aria-hidden="true">↗</span></a>
            <a href="https://spiffe.io/docs/latest/spiffe-specs/spiffe_federation/" target="_blank" rel="noreferrer">SPIFFE Federation <span aria-hidden="true">↗</span></a>
            <a href="https://istio.io/latest/docs/ambient/install/multicluster/multi-primary_multi-network/" target="_blank" rel="noreferrer">Istio ambient multicluster <span aria-hidden="true">↗</span></a>
          </div>
        </section>

        <section className="closing" aria-labelledby="closing-title">
          <div className="page-shell closing-inner">
            <p className="section-label section-label--light">Recommended next move</p>
            <h2 id="closing-title">Approve gateway-level identity—or fund the assertion proof.</h2>
            <p>Either choice keeps B01 and B02 honest as separate trust domains. What changes is the identity B02 is asked to authorize.</p>
            <a className="button button--light" href="#decision">Review the options</a>
          </div>
        </section>
      </main>

      <footer>
        <div className="page-shell footer-inner">
          <p><strong>Mesh Loop federation decision</strong><br />Evidence-led architecture report</p>
          <p>Istio 1.30.3 · Kubernetes 1.35.0<br />No product implementation implied</p>
          <a href="#top">Back to top ↑</a>
        </div>
      </footer>
    </>
  );
}
