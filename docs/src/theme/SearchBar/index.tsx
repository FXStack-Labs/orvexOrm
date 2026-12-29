// src/theme/SearchBar/index.tsx
// Wraps the search field of @easyops-cn/docusaurus-search-local, whose aria-label is always
// "Search": a screen reader would say it in English on the French site.
import {useEffect, useRef, type ComponentProps, type ReactNode} from 'react';
import {translate} from '@docusaurus/Translate';
import SearchBar from '@theme-original/SearchBar';

export default function SearchBarWrapper(props: ComponentProps<typeof SearchBar>): ReactNode {
  const wrapper = useRef<HTMLDivElement>(null);
  const label = translate({id: 'theme.SearchBar.label', message: 'Search'});

  useEffect(() => {
    wrapper.current?.querySelector('input')?.setAttribute('aria-label', label);
  });

  return (
    <div ref={wrapper} style={{display: 'contents'}}>
      <SearchBar {...props} />
    </div>
  );
}
