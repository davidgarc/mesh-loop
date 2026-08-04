import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useState } from "react";

import { FederationEvidenceScreen } from "./federation/FederationEvidenceScreen";

export function App(): JSX.Element {
  const [queryClient] = useState(() => new QueryClient());
  return (
    <QueryClientProvider client={queryClient}>
      <div className="federation-shell">
        <FederationEvidenceScreen />
      </div>
    </QueryClientProvider>
  );
}
