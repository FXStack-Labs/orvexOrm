// src/theme/SearchPage/index.tsx
// Wraps the search page of @easyops-cn/docusaurus-search-local. The plugin writes its robots
// meta as `property="robots"`, which search engines ignore: the page would get indexed.
// This wrapper adds the standard `name="robots"` form.
import type {ReactNode} from 'react';
import Head from '@docusaurus/Head';
import SearchPage from '@theme-original/SearchPage';

export default function SearchPageWrapper(): ReactNode {
  return (
    <>
      <Head>
        <meta name="robots" content="noindex, follow" />
      </Head>
      <SearchPage />
    </>
  );
}
