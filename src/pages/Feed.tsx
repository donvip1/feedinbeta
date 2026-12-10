import { useState, useEffect, useRef, useCallback, useMemo, memo } from 'react';
import { useNavigate, useLocation } from 'react-router-dom';
import { useAuth } from '@/hooks/useAuth';
import { useToast } from '@/hooks/use-toast';
import { BottomNav } from '@/components/navigation/BottomNav';
import { Search, Radio, MoreVertical } from 'lucide-react';
import { DropdownMenu, DropdownMenuContent, DropdownMenuItem, DropdownMenuTrigger } from '@/components/ui/dropdown-menu';
import { NotificationBell } from '@/components/notifications/NotificationBell';
import { Button } from '@/components/ui/button';
import { supabase } from '@/integrations/supabase/client';
import { useQuery } from '@tanstack/react-query';
import NativeCreationSheet from '@/components/post/NativeCreationSheet';
import NativeCameraView from '@/components/post/NativeCameraView';
import NativeGalleryPicker from '@/components/post/NativeGalleryPicker';
import PhotoPlusPostCreator from '@/components/post/PhotoPlusPostCreator';
import PostDetails from '@/components/post/PostDetails';
import ImmersivePostCard from '@/components/feed/ImmersivePostCard';
import { CreateStoryModal } from '@/components/stories/CreateStoryModal';
import { useViewedPosts } from '@/hooks/useViewedPosts';
import { useScrollPosition } from '@/hooks/useScrollPosition';
import { usePullToRefresh } from '@/hooks/usePullToRefresh';
import { FeedSkeleton } from '@/components/native/NativeLoadingSpinner';
import { LiveFeedCard } from '@/components/feed/LiveFeedCard';
import { InlineLiveCard } from '@/components/feed/InlineLiveCard';
import { FullscreenLiveViewer } from '@/components/feed/FullscreenLiveViewer';
import { feedCache } from '@/lib/feed-cache';
import { usePageRefresh } from '@/context/RefreshContext';
import { SectionErrorBoundary } from '@/components/shared/SectionErrorBoundary';
import { QueryErrorFallback } from '@/components/shared/QueryErrorFallback';
import { useOfflineMode } from '@/hooks/useOfflineMode';
import { OfflineBanner } from '@/components/shared/OfflineBanner';
import { InfiniteScrollSkeleton } from '@/components/feed/InfiniteScrollSkeleton';
import { PullToRefresh } from '@/components/feed/PullToRefresh';
import { SwipeableTabs } from '@/components/feed/SwipeableTabs';
import { useNativeFeatures } from '@/hooks/useNativeFeatures';
import { useFeedPreloader } from '@/hooks/useFeedPreloader';
import { useFeedAds, injectAdsIntoPosts, trackAdImpression } from '@/hooks/useFeedAds';
import { cn } from '@/lib/utils';

// How many posts render on first paint; the near-bottom handler reveals 10
// more at a time from the already-fetched list (see below). Rendering the
// whole 100-post rotation at once mounted ~100 video elements, ~100 realtime
// channels and ~600 status queries before the user saw a single post.
const INITIAL_RENDER_COUNT = 20;
const LOAD_MORE_COUNT = 10;

interface FeedPostRowProps {
  post: any;
  userId?: string;
  isPromoted: boolean;
  promoterName?: string;
  boostLevel?: string;
  allPosts: any[];
  allVideoPosts: any[];
  activeTab: 'videos' | 'photosText' | 'live';
  layoutType: 'video' | 'photo-text';
  globalMuted: boolean;
  isGlobalImmersive: boolean;
  onCommentsOpenChange: (open: boolean) => void;
  onInteractionStart: () => void;
  onInteractionEnd: () => void;
  onMarkAsViewed: (postId: string) => void;
  onGlobalMuteToggle: () => void;
  onImmersiveModeChange: (isImmersive: boolean) => void;
  onRevealNav: () => void;
}

// One memoised row per post. Feed re-renders on every scroll chrome toggle
// (showNav) and pull-to-refresh tick; without this, the inline per-post
// closures created in the map defeated ImmersivePostCard's memo() and every
// mounted card re-rendered on each of those renders. All callbacks here are
// stable (or built with useCallback from the post id), so a row only
// re-renders when its own post object or the list identity changes.
const FeedPostRow = memo(function FeedPostRow({
  post,
  userId,
  isPromoted,
  promoterName,
  boostLevel,
  allPosts,
  allVideoPosts,
  activeTab,
  layoutType,
  globalMuted,
  isGlobalImmersive,
  onCommentsOpenChange,
  onInteractionStart,
  onInteractionEnd,
  onMarkAsViewed,
  onGlobalMuteToggle,
  onImmersiveModeChange,
  onRevealNav,
}: FeedPostRowProps) {
  const handlePostView = useCallback(() => {
    if (post._isAd && post._adData && userId) {
      trackAdImpression(userId, post._adData.ad_id);
    } else {
      onMarkAsViewed(post.id);
    }
  }, [post._isAd, post._adData, post.id, userId, onMarkAsViewed]);

  return (
    <div
      className={cn(
        // Videos tab: snap scrolling (TikTok-style)
        // Photo+ tab: no snap, free-flowing with card spacing
        activeTab === 'videos' && 'snap-start snap-always',
        activeTab === 'photosText' && 'mb-2 mx-3'
      )}
    >
      <ImmersivePostCard
        post={post}
        isPromoted={isPromoted}
        promoterName={promoterName}
        boostLevel={boostLevel}
        onCommentsOpenChange={onCommentsOpenChange}
        onInteractionStart={onInteractionStart}
        onInteractionEnd={onInteractionEnd}
        onView={handlePostView}
        allPosts={allPosts}
        allVideoPosts={allVideoPosts}
        onMarkAsViewed={onMarkAsViewed}
        layoutType={layoutType}
        globalMuted={globalMuted}
        onGlobalMuteToggle={onGlobalMuteToggle}
        onImmersiveModeChange={onImmersiveModeChange}
        onImmersiveTap={onRevealNav}
        isGlobalImmersive={isGlobalImmersive}
      />
    </div>
  );
});

const Feed = () => {
  const navigate = useNavigate();
  const location = useLocation();
  const { user, loading: authLoading } = useAuth();
  const { toast } = useToast();
  const { haptic } = useNativeFeatures();
  const [activeTab, setActiveTab] = useState<'videos' | 'photosText' | 'live'>('videos');
  
  // Tab configuration for swipe gestures - Videos, Photos & Text, Live indicator
  const tabs: ('videos' | 'photosText' | 'live')[] = ['videos', 'photosText', 'live'];
  const activeTabIndex = tabs.indexOf(activeTab);
  
  const handleTabChange = useCallback((index: number) => {
    setActiveTab(tabs[index]);
  }, []);
  const { containerRef: scrollContainerRef } = useScrollPosition('feed');
  const [postStep, setPostStep] = useState<'selector' | 'video' | 'videoGallery' | 'story' | 'photoplus' | null>(null);
  const [selectedMedia, setSelectedMedia] = useState<{ url: string; type: 'image' | 'video'; file: File }[]>([]);
  const [currentMediaIndex, setCurrentMediaIndex] = useState(0);
  const [isCommentsOpen, setIsCommentsOpen] = useState(false);
  const [showNav, setShowNav] = useState(true);
  // Mobile parity: on phone widths the feed opens in the fullscreen immersive
  // mode, like the Flutter app. Desktop keeps the previous non-immersive feed.
  const [isImmersiveMode, setIsImmersiveMode] = useState(
    () => typeof window !== 'undefined' && window.innerWidth < 768
  ); // Fullscreen immersive mode
  const [showLiveViewer, setShowLiveViewer] = useState(false); // Fullscreen live content viewer
  const scrollTimeout = useRef<NodeJS.Timeout | null>(null);
  const topBarHideTimer = useRef<NodeJS.Timeout | null>(null); // Immersive top-bar auto-hide (Flutter 2s delay)
  const { viewedPostIds, markAsViewed } = useViewedPosts();
  const initialViewedRef = useRef<string[]>([]);
  const hasInitializedRef = useRef(false);
  const [displayPosts, setDisplayPosts] = useState<any[]>([]);
  // Full ads-injected list for the active tab; only the first
  // revealedCountRef.current items are rendered (windowing, see below).
  const fullDisplayRef = useRef<any[]>([]);
  const revealedCountRef = useRef(INITIAL_RENDER_COUNT);
  const displayListKeyRef = useRef('');
  
  const allVideoPostsRef = useRef<any[]>([]);
  const [isLoadingMore, setIsLoadingMore] = useState(false);
  
  // Global mute state - persists across all feed videos
  const [globalMuted, setGlobalMuted] = useState(false); // Default unmuted - user can mute manually
  const toggleGlobalMute = useCallback(() => {
    setGlobalMuted(prev => !prev);
  }, []);

  // Fetch sponsored/promoted ads for the feed
  const { data: feedAds } = useFeedAds();

  // Fetch live content count for indicator (always enabled) - real-time with fast refetch
  const { data: liveCount, refetch: refetchLiveCount } = useQuery({
    queryKey: ['feed-live-count'],
    queryFn: async () => {
      const [{ count: streamsCount }, { count: spacesCount }] = await Promise.all([
        supabase.from('live_streams').select('*', { count: 'exact', head: true }).eq('status', 'live'),
        supabase.from('live_spaces').select('*', { count: 'exact', head: true }).eq('status', 'live'),
      ]);
      return (streamsCount || 0) + (spacesCount || 0);
    },
    refetchInterval: false, // No polling - use realtime updates only
    staleTime: Infinity, // Never auto-refetch to prevent scroll resets
  });

  // Fetch live content for the Live tab - optimized for real-time
  const { data: liveContent, refetch: refetchLive, isLoading: isLoadingLive } = useQuery({
    queryKey: ['feed-live-content'],
    queryFn: async () => {
      console.log('[Feed] Fetching live content...');
      
      // Fetch live streams - use case-insensitive check
      const { data: streams, error: streamsError } = await supabase
        .from('live_streams')
        .select('id, title, status, viewer_count, thumbnail_url, user_id')
        .ilike('status', 'live')
        .order('viewer_count', { ascending: false })
        .limit(20);

      if (streamsError) {
        console.error('[Feed] Error fetching streams:', streamsError);
      } else {
        console.log('[Feed] Live streams found:', streams?.length || 0);
      }

      // Fetch live spaces - use case-insensitive check
      const { data: spaces, error: spacesError } = await supabase
        .from('live_spaces')
        .select('id, title, status, viewer_count, topic_category, share_link, user_id')
        .ilike('status', 'live')
        .order('viewer_count', { ascending: false })
        .limit(20);

      if (spacesError) {
        console.error('[Feed] Error fetching spaces:', spacesError);
      } else {
        console.log('[Feed] Live spaces found:', spaces?.length || 0);
      }

      const allUserIds = [
        ...(streams || []).map(s => s.user_id),
        ...(spaces || []).map(s => s.user_id)
      ].filter(Boolean);

      if (allUserIds.length === 0) {
        console.log('[Feed] No live content found');
        return [];
      }

      const { data: profiles } = await supabase
        .from('profiles')
        .select('id, display_name, username, avatar_url')
        .in('id', allUserIds);

      const profileMap = new Map(profiles?.map(p => [p.id, p]) || []);

      const liveItems = [
        ...(streams || []).map(s => ({
          ...s,
          type: 'video' as const,
          host: profileMap.get(s.user_id) || { display_name: 'Unknown Host', username: 'unknown', avatar_url: '' }
        })),
        ...(spaces || []).map(s => ({
          ...s,
          type: 'space' as const,
          host: profileMap.get(s.user_id) || { display_name: 'Unknown Host', username: 'unknown', avatar_url: '' }
        }))
      ];

      console.log('[Feed] Total live items:', liveItems.length);

      // Sort by viewer count
      return liveItems.sort((a, b) => (b.viewer_count || 0) - (a.viewer_count || 0));
    },
    // Only poll when user is actively on the live tab
    refetchInterval: activeTab === 'live' ? 15000 : false, // 15s only on live tab
    staleTime: 1000 * 60 * 2, // 2 minutes
    // Do not fetch at all until the user opens the Live tab: on the feed's
    // first paint this query cost 2 list queries + a profiles query for
    // content that is not on screen.
    enabled: !!user && activeTab === 'live',
  });

  // Fetch inline live content for For You feed (separate query for inline cards)
  const { data: inlineLiveContent } = useQuery({
    queryKey: ['feed-inline-live'],
    queryFn: async () => {
      // Get top 3 live content to show inline in feed
      const [{ data: streams }, { data: spaces }] = await Promise.all([
        supabase
          .from('live_streams')
          .select('id, title, status, viewer_count, thumbnail_url, user_id')
          .eq('status', 'live')
          .order('viewer_count', { ascending: false })
          .limit(2),
        supabase
          .from('live_spaces')
          .select('id, title, status, viewer_count, topic_category, user_id')
          .eq('status', 'live')
          .order('viewer_count', { ascending: false })
          .limit(2),
      ]);

      const allUserIds = [
        ...(streams || []).map(s => s.user_id),
        ...(spaces || []).map(s => s.user_id)
      ].filter(Boolean);

      if (allUserIds.length === 0) return [];

      const { data: profiles } = await supabase
        .from('profiles')
        .select('id, display_name, username, avatar_url')
        .in('id', allUserIds);

      const profileMap = new Map(profiles?.map(p => [p.id, p]) || []);

      return [
        ...(streams || []).map(s => ({
          ...s,
          type: 'video' as const,
          host: profileMap.get(s.user_id) || { display_name: 'Unknown Host', username: 'unknown', avatar_url: '' }
        })),
        ...(spaces || []).map(s => ({
          ...s,
          type: 'space' as const,
          host: profileMap.get(s.user_id) || { display_name: 'Unknown Host', username: 'unknown', avatar_url: '' }
        }))
      ].slice(0, 3); // Max 3 inline items
    },
    enabled: false, // Inline live content disabled - users access live content via Live tab only
    refetchInterval: 5000,
    staleTime: 0,
  });

  // Subscribe to live content changes - only refetch when on live tab
  useEffect(() => {
    if (activeTab !== 'live') return; // Don't subscribe unless on live tab
    
    const channel = supabase
      .channel('feed-live-updates')
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'live_streams',
      }, () => {
        refetchLiveCount();
        refetchLive();
      })
      .on('postgres_changes', {
        event: '*',
        schema: 'public',
        table: 'live_spaces',
      }, () => {
        refetchLiveCount();
        refetchLive();
      })
      .subscribe();

    return () => {
      supabase.removeChannel(channel);
    };
  }, [activeTab, refetchLive, refetchLiveCount]);
  
  // Offline mode support
  const { isOffline, cachedPosts, lastSyncTime, updateSyncTime } = useOfflineMode(user?.id);

  // Capture viewed posts only once when component mounts or tab changes
  useEffect(() => {
    if (!hasInitializedRef.current) {
      initialViewedRef.current = [...viewedPostIds];
      hasInitializedRef.current = true;
    }
  }, []);

  // Reset when tab changes
  useEffect(() => {
    initialViewedRef.current = [...viewedPostIds];
  }, [activeTab]);

  // Handle navigation state from post creators and sub-pages
  useEffect(() => {
    const state = location.state as { 
      activeTab?: 'videos' | 'photosText' | 'live'; 
      scrollToTop?: boolean;
      preserveFeed?: boolean;
      openCreate?: boolean;
    } | null;
    
    if (state?.activeTab) {
      setActiveTab(state.activeTab);
    }
    // Open the creation sheet when the bottom bar "+" was tapped elsewhere
    if (state?.openCreate) {
      setPostStep('selector');
    }
    if (state?.scrollToTop && scrollContainerRef.current) {
      scrollContainerRef.current.scrollTo({ top: 0, behavior: 'instant' });
    }
    // Note: preserveFeed is handled in the session key useEffect
    // Clear state after processing to prevent re-triggering
    if (state?.activeTab || state?.scrollToTop || state?.openCreate) {
      window.history.replaceState({}, document.title);
    }
  }, [location.state]);

  // Helper function to fetch posts directly as fallback
  const fetchFallbackPosts = async (excludeUserId?: string) => {
    const query = supabase
      .from('posts')
      .select(`
        *,
        profiles:user_id (username, display_name, avatar_url),
        original_post:original_post_id (
          id, user_id, content, media_url, media_type, media_urls, media_types, created_at,
          profiles:user_id (username, display_name, avatar_url)
        )
      `)
      .eq('status', 'active')
      .order('created_at', { ascending: false })
      .limit(50);

    if (excludeUserId) {
      query.neq('user_id', excludeUserId);
    }

    const { data, error } = await query;
    
    if (error) {
      console.error('Fallback posts error:', error);
      return [];
    }
    
    return (data || []).map(post => ({
      ...post,
      _isPromoted: false,
      _boostLevel: null,
      _relevanceScore: 0
    }));
  };

  // Helper function to fetch posts for a specific tab using the new rotation system
  const fetchTabPosts = useCallback(async (tab: 'following' | 'forYou', userId: string, sessionKey: number) => {
    try {
      // Use the get_feed_with_rotation function with session-based randomization
      // Each different sessionKey produces a different random order (TikTok/YouTube style)
      // New posts (last 24h) get priority, then unviewed, then viewed posts
      const feedType = tab === 'following' ? 'following' : 'forYou';
      
      // Create a unique session seed from the session key
      // This makes posts appear in different random order each time user returns
      const sessionSeed = `${sessionKey}-${userId.substring(0, 8)}`;
      
      const { data, error } = await supabase.rpc('get_feed_with_rotation', {
        p_user_id: userId,
        p_limit: 100,
        p_offset: 0,
        p_feed_type: feedType,
        p_media_filter: 'all',
        p_session_seed: sessionSeed
      });
      
      if (error) {
        console.error('Feed rotation error:', error);
        // Fall back to old method - don't exclude user's own posts
        return await fetchFallbackPosts();
      }
      
      if (!data || data.length === 0) {
        return await fetchFallbackPosts();
      }
      
      // Enrich with profile data
      return await enrichPostsWithProfiles(data);
    } catch (err) {
      console.error('Feed RPC error:', err);
      return await fetchFallbackPosts();
    }
  }, []);

  // Helper to enrich posts with profile data
  const enrichPostsWithProfiles = useCallback(async (feedData: any[]) => {
    const postIds = feedData.map(p => p.id);
    
    const { data: fullPosts, error: postsError } = await supabase
      .from('posts')
      .select(`
        *,
        profiles:user_id (username, display_name, avatar_url),
        original_post:original_post_id (
          id, user_id, content, media_url, media_type, media_urls, media_types, created_at,
          profiles:user_id (username, display_name, avatar_url)
        )
      `)
      .in('id', postIds);

    if (postsError || !fullPosts) {
      console.error('Posts fetch error:', postsError);
      return [];
    }

    // Get promoter profiles for promoted posts
    const promoterIds = feedData
      .filter(p => p.is_promoted && p.promoter_id)
      .map(p => p.promoter_id);
    
    let promoterMap = new Map<string, string>();
    if (promoterIds.length > 0) {
      const { data: promoters } = await supabase
        .from('profiles')
        .select('id, display_name, username')
        .in('id', promoterIds);
      
      promoterMap = new Map(
        (promoters || []).map(p => [p.id, p.display_name || p.username || 'Unknown'])
      );
    }

    // Create maps for ordering and metadata
    const postMap = new Map(fullPosts.map(p => [p.id, p]));
    const metaMap = new Map(feedData.map(p => [p.id, { 
      is_promoted: p.is_promoted, 
      is_new_post: p.is_new_post,
      relevance_score: p.relevance_score || 0,
      boost_level: p.boost_level || null,
      promoter_id: p.promoter_id || null
    }]));
    
    // Return posts in the order from the feed function
    const orderedPosts = postIds
      .map(id => postMap.get(id))
      .filter(Boolean)
      .map(post => {
        const meta = metaMap.get(post!.id);
        const promoterId = meta?.promoter_id || null;
        const promoterName = promoterId ? promoterMap.get(promoterId) : null;
        return {
          ...post!,
          _isPromoted: meta?.is_promoted || false,
          _isNewPost: meta?.is_new_post || false,
          _relevanceScore: meta?.relevance_score || 0,
          _boostLevel: meta?.boost_level || null,
          _promoterId: promoterId,
          _promoterName: promoterName || null
        };
      });

    // Cache the results
    feedCache.set('forYou', orderedPosts);

    return orderedPosts;
  }, []);

  // Track session for random feed rotation - changes trigger new random order
  const [feedSessionKey, setFeedSessionKey] = useState(() => Date.now());
  const mountTimeRef = useRef(Date.now());
  
  // Generate new session key on mount UNLESS returning from a sub-page (e.g., Promote)
  // This preserves feed position when navigating back from post actions
  useEffect(() => {
    const state = location.state as { preserveFeed?: boolean } | null;
    
    // Skip session reset if we're returning from a sub-page that wants to preserve feed
    if (state?.preserveFeed) {
      console.log('[Feed] Preserving feed session - returning from sub-page');
      // Clear the state to prevent affecting future navigations
      window.history.replaceState({}, document.title);
      return;
    }
    
    const newSessionKey = Date.now();
    console.log('[Feed] Component mounted - new session key:', newSessionKey);
    // NOTE: the IndexedDB feed cache is deliberately NOT cleared here (or
    // on foreground return below). The cached page is the instant first
    // paint below; the fresh fetch below still runs and replaces it, so
    // rotation freshness is unchanged. Clearing it on every mount defeated
    // the cache entirely.
    setFeedSessionKey(newSessionKey);
    mountTimeRef.current = newSessionKey;
  }, []);

  // Also generate new session key when user returns to app from background
  useEffect(() => {
    const handleVisibilityChange = () => {
      if (document.visibilityState === 'visible' && user) {
        const newSessionKey = Date.now();
        console.log('[Feed] App returned to foreground - new session key:', newSessionKey);
        setFeedSessionKey(newSessionKey);
      }
    };

    document.addEventListener('visibilitychange', handleVisibilityChange);
    return () => document.removeEventListener('visibilitychange', handleVisibilityChange);
  }, [user]);

  // ONE shared fetch for both tabs, split client-side below. Previously the
  // Videos and Photos tabs each ran their own useQuery that called the same
  // rotation RPC (p_limit 100) + the same 100-row enrichment query, so every
  // feed open cost 2x RPC + 2x enrichment for the exact same 100 posts.
  // The rotation order is unchanged: both tabs still derive from the same
  // single ordered list, filtered exactly as before.
  const { data: allPosts, isLoading, refetch } = useQuery({
    queryKey: ['feed-posts', user?.id, feedSessionKey],
    queryFn: async () => {
      if (!user) return [];
      console.log('[Feed] Fetching fresh posts with session rotation:', feedSessionKey);

      // Pass feedSessionKey to get different random order each visit
      const posts = await fetchTabPosts('forYou', user.id, feedSessionKey);
      console.log('[Feed] Got', posts.length, 'posts');
      return posts;
    },
    enabled: !!user,
    staleTime: 0, // Always consider stale to trigger refetch on navigation
    gcTime: 0, // Don't cache - always get fresh
    refetchOnWindowFocus: false, // We handle this manually
  });

  // Per-tab views of the single rotation list (same filters as before)
  const videoPosts = useMemo(
    () =>
      (allPosts || []).filter(
        (p: any) => p.media_type === 'video' || p.original_post?.media_type === 'video'
      ),
    [allPosts]
  );
  const photosTextPosts = useMemo(
    () =>
      (allPosts || []).filter(
        (p: any) =>
          p.media_type !== 'video' &&
          (!p.original_post || p.original_post.media_type !== 'video')
      ),
    [allPosts]
  );

  // Derive current posts based on active tab
  const posts = activeTab === 'videos' ? videoPosts : photosTextPosts;

  // Instant first paint: while the fresh rotation is loading, show the
  // previous session's cached page (5-min TTL in IndexedDB) for this tab.
  // The fresh fetch above still runs and replaces it as soon as it lands,
  // so this is stale-while-revalidate, not stale data.
  const cachedTabPosts = useMemo(() => {
    if (!cachedPosts.length) return [];
    return cachedPosts.filter((p: any) =>
      activeTab === 'videos'
        ? p.media_type === 'video' || p.original_post?.media_type === 'video'
        : p.media_type !== 'video' &&
          (!p.original_post || p.original_post.media_type !== 'video')
    );
  }, [cachedPosts, activeTab]);
  const effectivePosts = posts && posts.length > 0 ? posts : isLoading ? cachedTabPosts : posts;

  // Update refs when posts change
  useEffect(() => {
    if (posts && posts.length > 0) {
      allVideoPostsRef.current = posts.filter((p: any) =>
        p.media_type === 'video' ||
        ((p.post_type === 'refeed' || p.post_type === 'quote') && p.original_post?.media_type === 'video')
      );
    }
  }, [posts]);

  // Aggressive media preloading for app-like speed
  useFeedPreloader(posts || [], !!posts && posts.length > 0);

  const handleRefresh = useCallback(async () => {
    if (isOffline) {
      toast({
        title: "You're offline",
        description: 'Connect to the internet to refresh.',
        variant: 'destructive',
      });
      return;
    }
    await refetch();
    updateSyncTime();
  }, [isOffline, refetch, updateSyncTime, toast]);

  const { 
    containerRef, 
    isPulling, 
    pullDistance, 
    pullProgress, 
    isRefreshing 
  } = usePullToRefresh({
    onRefresh: handleRefresh,
    threshold: 80,
  });

  // Subscribe to silent refresh from navigation
  usePageRefresh('feed', useCallback(() => {
    // Silent background refetch - no loading indicators
    refetch();
  }, [refetch]));

  // Build the display list (with sponsored ads injected) and render only
  // the first window of it. The full fetched rotation (up to 100 posts) used
  // to render all at once; now only INITIAL_RENDER_COUNT mount and the
  // near-bottom handler below reveals LOAD_MORE_COUNT more at a time from
  // the already-fetched list — no extra network. The revealed count is kept
  // across refetches/ads arriving, and reset only when the underlying list
  // changes (tab switch or new session), so scrolling depth survives.
  useEffect(() => {
    // Inject sponsored ads every 4 posts for higher visibility
    const postsWithAds = feedAds && feedAds.length > 0
      ? injectAdsIntoPosts(effectivePosts, feedAds as any, 4)
      : effectivePosts;
    fullDisplayRef.current = postsWithAds;
    const listKey = `${activeTab}:${feedSessionKey}`;
    if (displayListKeyRef.current !== listKey) {
      displayListKeyRef.current = listKey;
      revealedCountRef.current = INITIAL_RENDER_COUNT;
    }
    setDisplayPosts(postsWithAds.slice(0, revealedCountRef.current));
  }, [effectivePosts, feedAds, activeTab, feedSessionKey]);

  // Infinite scroll handler - NO cycling, posts only appear once until database allows reset
  useEffect(() => {
    const container = containerRef.current;
    if (!container) return;

    let debounceTimer: NodeJS.Timeout | null = null;

    const handleScroll = () => {
      const { scrollTop, scrollHeight, clientHeight } = container;

      // In immersive fullscreen only, auto-hide the top/bottom chrome while
      // scrolling between videos and reveal it shortly after scrolling
      // stops (mobile parity). In normal (non-immersive) mode the header
      // and bottom bar are pinned like the mobile app and never hide.
      // setShowNav with the same value bails out of re-rendering, so the
      // per-event calls below are cheap once rows are memoised.
      if (isImmersiveMode) {
        setShowNav(false);
        if (scrollTimeout.current) {
          clearTimeout(scrollTimeout.current);
        }
        scrollTimeout.current = setTimeout(() => {
          setShowNav(true);
        }, 900);
      }

      const isNearBottom = scrollTop + clientHeight >= scrollHeight - 500;

      if (isNearBottom && revealedCountRef.current < fullDisplayRef.current.length && !isLoadingMore) {
        // Show skeleton loading
        setIsLoadingMore(true);

        // Debounce revealing more posts
        if (debounceTimer) clearTimeout(debounceTimer);
        debounceTimer = setTimeout(() => {
          revealedCountRef.current = Math.min(
            revealedCountRef.current + LOAD_MORE_COUNT,
            fullDisplayRef.current.length
          );
          setDisplayPosts(fullDisplayRef.current.slice(0, revealedCountRef.current));
          setIsLoadingMore(false);
        }, 300);
      }
    };

    container.addEventListener('scroll', handleScroll, { passive: true });
    return () => {
      container.removeEventListener('scroll', handleScroll);
      if (debounceTimer) clearTimeout(debounceTimer);
    };
  }, [isLoadingMore, isImmersiveMode]);

  // Note: Visibility change handler for feed rotation is now in the session key effect above

  // Pinned chrome in normal mode: whenever the feed leaves immersive
  // fullscreen, make sure the header and bottom bar are visible again,
  // in case the chrome was hidden when immersive mode ended.
  useEffect(() => {
    if (!isImmersiveMode) setShowNav(true);
  }, [isImmersiveMode]);

  // Immersive fullscreen auto-hide (Flutter parity: the Flutter chrome state
  // machine hides the top chrome 2s after a video starts playing, and the
  // top bar is only part of the "full" chrome stage). While a video plays in
  // immersive mode the top bar hides itself; it comes back on scroll-stop
  // (existing handler above) or on tap (onImmersiveTap below), then hides
  // again after 2s. Gated to the Videos tab — Photos/Live keep the bar,
  // like Flutter's isImmersiveSurfaceActive gate. Desktop/non-immersive
  // feeds never auto-hide the bar.
  useEffect(() => {
    if (!isImmersiveMode || activeTab !== 'videos' || !showNav) return;
    topBarHideTimer.current = setTimeout(() => {
      setShowNav(false);
    }, 2000);
    return () => {
      if (topBarHideTimer.current) clearTimeout(topBarHideTimer.current);
    };
  }, [isImmersiveMode, activeTab, showNav]);

  useEffect(() => {
    if (authLoading) return;
    
    if (!user) {
      navigate('/auth');
      return;
    }
    
    localStorage.setItem('currentUserId', user.id);
  }, [user, authLoading, navigate]);

  // NOTE: the old window scroll listener lived here. It is removed: the
  // feed scrolls inside its own container (see the handler above), so
  // window.scrollY never changes on this page and the listener only ever
  // re-ran setShowNav per event. Chrome hiding on interaction is handled
  // by handleInteractionStart/End below.

  const handleInteractionStart = useCallback(() => {
    // Only immersive fullscreen hides the chrome on interaction; in normal
    // mode the header and bottom bar stay pinned (mobile parity).
    if (isImmersiveMode) setShowNav(false);
  }, [isImmersiveMode]);

  const handleInteractionEnd = useCallback(() => {
    if (isImmersiveMode) setShowNav(true);
  }, [isImmersiveMode]);

  // Stable tap handler for rows: reveals the top bar in immersive mode.
  const handleRevealNav = useCallback(() => {
    setShowNav(true);
  }, []);

  // The scroll container needs TWO refs on the same element: usePullToRefresh
  // (touch handlers) and useScrollPosition (save/restore). Previously only
  // the pull-to-refresh ref was attached, so scroll-position restore and the
  // scrollToTop navigation state silently did nothing (null ref).
  const setContainerRefs = useCallback(
    (el: HTMLDivElement | null) => {
      (containerRef as React.MutableRefObject<HTMLDivElement | null>).current = el;
      (scrollContainerRef as React.MutableRefObject<HTMLDivElement | null>).current = el;
    },
    [containerRef, scrollContainerRef]
  );

  const handleCreatePost = () => {
    // Pause all videos when opening post creation
    const videos = document.querySelectorAll('video');
    videos.forEach(video => {
      video.pause();
    });
    setPostStep('selector');
  };

  // Enhanced post submit with optimistic update
  const handlePostSubmit = async () => {
    setPostStep(null);
    setSelectedMedia([]);
    setCurrentMediaIndex(0);
    
    // Immediately refetch to get the new post
    await refetch();
    
    // Show success feedback
    toast({
      title: 'Post created!',
      description: 'Your post is now live.',
    });
  };

  const handleGalleryMediaSelect = (files: { url: string; type: 'image' | 'video'; file: File }[]) => {
    setSelectedMedia(files);
    setCurrentMediaIndex(0);
    setPostStep('videoGallery');
  };

  const handleMediaEdit = (editedMedia: { url: string; type: 'image' | 'video'; file: File }) => {
    // For now, just go to details - can add multi-media editing later
    setPostStep('videoGallery');
  };

  return (
    <div className="min-h-screen bg-black native-feed-container relative">
      {/* Offline Banner */}
      <OfflineBanner 
        isOffline={isOffline} 
        lastSyncTime={lastSyncTime} 
        onRetry={() => !isOffline && refetch()}
      />
      
      {/* Feed top bar — mobile parity: feedIn logo | Videos / Photos / Live |
          search, notifications, overflow menu. In list mode (Photos, Live,
          desktop Videos) it is a SOLID opaque bar (bg-black, like the
          mobile app's dark header) so scrolling post captions, photos and
          action rows can never show through it and collide with the logo,
          tabs and icons — the previous transparent fixed header let feed
          content show through mid-scroll. In immersive fullscreen it stays
          transparent, floating over the playing video (z-[60]), and hides
          with the chrome while scrolling or 2s after a video starts
          playing. On phone widths it is one compact row (Flutter: 20px
          logo, 16px tabs, 24px icons, 12/6/4/8 padding) — smaller
          text/icons and tighter gaps than desktop so logo, tabs and icons
          fit at 360px wide without lapping over each other. */}
      <div className={cn(
        "fixed top-0 left-0 right-0 pt-safe-area pointer-events-none transition-all duration-300",
        isImmersiveMode ? "z-[60]" : "z-40 bg-black border-b border-white/10",
        showNav ? "translate-y-0 opacity-100" : "-translate-y-full opacity-0"
      )}>
          <div className="flex items-center justify-between gap-2 px-3 py-2 sm:px-4 sm:py-3 pointer-events-auto">
            {/* Left - feedIn logo */}
            <button
              onClick={() => {
                haptic('selection');
                setActiveTab('videos');
              }}
              className="shrink-0 whitespace-nowrap text-lg sm:text-xl font-extrabold tracking-tight text-white drop-shadow-lg"
              aria-label="FeedIn home"
            >
              feed<span className="text-pink-500">In</span>
            </button>
            
            {/* Centered Tabs */}
            <div className="flex min-w-0 shrink-0 items-center justify-center gap-2.5 sm:gap-4">
              <button
                onClick={() => {
                  haptic('selection');
                  setActiveTab('videos');
                }}
                className={`shrink-0 whitespace-nowrap text-[13px] sm:text-sm font-semibold transition-all drop-shadow-lg border-b-2 pb-0.5 ${
                  activeTab === 'videos'
                    ? 'text-white border-white'
                    : 'text-white/60 border-transparent'
                }`}
              >
                Videos
              </button>
              <button
                onClick={() => {
                  haptic('selection');
                  setActiveTab('photosText');
                }}
                className={`shrink-0 whitespace-nowrap text-[13px] sm:text-sm font-semibold transition-all drop-shadow-lg border-b-2 pb-0.5 ${
                  activeTab === 'photosText'
                    ? 'text-white border-white'
                    : 'text-white/60 border-transparent'
                }`}
              >
                Photos
              </button>
              {/* Live Tab - switches to the in-feed Live tab (mobile parity) */}
              <button
                onClick={() => {
                  haptic('selection');
                  setActiveTab('live');
                }}
                className={cn(
                  "shrink-0 whitespace-nowrap text-[13px] sm:text-sm font-semibold transition-all drop-shadow-lg flex items-center gap-1 sm:gap-1.5 border-b-2 pb-0.5",
                  activeTab === 'live' ? "text-white border-white" : "text-white/60 hover:text-white border-transparent"
                )}
              >
                <span className="relative flex h-2 w-2 sm:h-2.5 sm:w-2.5">
                  {(liveCount || 0) > 0 ? (
                    <>
                      <span className="animate-ping absolute inline-flex h-full w-full rounded-full bg-destructive opacity-75"></span>
                      <span className="relative inline-flex rounded-full h-2 w-2 sm:h-2.5 sm:w-2.5 bg-destructive"></span>
                    </>
                  ) : (
                    <span className="relative inline-flex rounded-full h-2 w-2 sm:h-2.5 sm:w-2.5 bg-white/40"></span>
                  )}
                </span>
                Live
                {(liveCount || 0) > 0 && (
                  <span className="hidden min-[400px]:inline text-xs font-bold text-destructive">({liveCount})</span>
                )}
              </button>
            </div>

            {/* Right icons - Search, Notifications, overflow menu */}
            <div className="flex shrink-0 items-center gap-0.5 sm:gap-1">
              <Button
                variant="ghost"
                size="icon"
                onClick={() => navigate('/feed/search')}
                className="h-8 w-8 sm:h-10 sm:w-10 text-white/80 hover:text-white hover:bg-white/10"
                aria-label="Search"
              >
                <Search className="w-5 h-5 drop-shadow-lg" />
              </Button>
              <NotificationBell className="h-8 w-8 sm:h-10 sm:w-10" />
              <DropdownMenu>
                <DropdownMenuTrigger asChild>
                  <Button
                    variant="ghost"
                    size="icon"
                    className="h-8 w-8 sm:h-10 sm:w-10 text-white/80 hover:text-white hover:bg-white/10"
                    aria-label="More options"
                  >
                    <MoreVertical className="w-5 h-5 drop-shadow-lg" />
                  </Button>
                </DropdownMenuTrigger>
                <DropdownMenuContent align="end">
                  <DropdownMenuItem onClick={() => user && navigate(`/profile/${user.id}`)}>
                    My Profile
                  </DropdownMenuItem>
                  <DropdownMenuItem onClick={() => navigate('/groups')}>
                    Groups
                  </DropdownMenuItem>
                  <DropdownMenuItem onClick={() => navigate('/settings')}>
                    Settings
                  </DropdownMenuItem>
                  <DropdownMenuItem onClick={() => navigate('/settings/help')}>
                    Help &amp; Support
                  </DropdownMenuItem>
                </DropdownMenuContent>
              </DropdownMenu>
            </div>
          </div>
        </div>

      <SwipeableTabs
        activeIndex={activeTabIndex}
        onTabChange={handleTabChange}
        tabCount={tabs.length}
      >
        <div
          ref={setContainerRefs}
          className={cn(
            "w-full mx-auto overflow-y-scroll scroll-smooth native-scroll-container relative",
            // Videos tab uses snap scrolling (TikTok-style), Photo+ uses free-flowing (Facebook-style)
            activeTab === 'videos' && "snap-y snap-mandatory",
            // In immersive mode, container takes full viewport for seamless fullscreen scrolling
            isImmersiveMode ? "h-[100dvh] fixed inset-0 z-50 bg-black" : "h-[calc(100dvh-68px)]"
          )}
          data-scrollable="true"
        >
          {/* Pull to Refresh Indicator */}
          <PullToRefresh 
            pullDistance={pullDistance}
            pullProgress={pullProgress}
            isRefreshing={isRefreshing}
          />
        
        {activeTab === 'live' ? (
          // Live content tab
          <div className="p-4 pt-20 space-y-4">
            {liveContent && liveContent.length > 0 ? (
              liveContent.map((item) => (
                <LiveFeedCard
                  key={item.id}
                  item={{
                    ...item,
                    status: item.status as 'live' | 'ended',
                    type: item.type as 'video' | 'space'
                  }}
                  onClick={() => {
                    if (item.type === 'video') {
                      navigate(`/live/stream/${item.id}`);
                    } else {
                      navigate(`/live/space/${item.id}`);
                    }
                  }}
                />
              ))
            ) : (
              <div className="flex flex-col items-center justify-center py-20 text-center">
                <div className="relative w-24 h-24 mb-6">
                  <Radio className="w-24 h-24 text-muted-foreground/30" />
                  <div className="absolute inset-0 flex items-center justify-center">
                    <div className="w-8 h-8 bg-destructive/20 rounded-full animate-ping" />
                  </div>
                </div>
                <h3 className="text-xl font-semibold mb-2">No Live Content</h3>
                <p className="text-muted-foreground mb-6 max-w-xs">
                  Be the first to go live and share your moment with the world!
                </p>
                <Button 
                  className="bg-destructive hover:bg-destructive/90"
                  onClick={() => navigate('/live')}
                >
                  <Radio className="w-4 h-4 mr-2" />
                  Start Streaming
                </Button>
              </div>
            )}
          </div>
        ) : isLoading && displayPosts.length === 0 ? (
          <FeedSkeleton />
        ) : displayPosts && displayPosts.length > 0 ? (
          <SectionErrorBoundary sectionName="Feed Posts" onRetry={() => refetch()}>
            {/* Spacer to clear the fixed header in list mode: the header is
                a solid opaque bar there, so the first post must start below
                it instead of tucking underneath it. No spacer in immersive
                fullscreen, where the header floats transparently over the
                video and hides on its own. */}
            {!isImmersiveMode && <div className="h-16" />}

            {displayPosts.map((post) => (
              <FeedPostRow
                key={post._cycleKey || post.id}
                post={post}
                userId={user?.id}
                isPromoted={post._isPromoted || post._isSponsored || false}
                promoterName={post._promoterId === user?.id ? 'me' : post._promoterName}
                boostLevel={post._boostLevel}
                allPosts={displayPosts}
                allVideoPosts={allVideoPostsRef.current}
                activeTab={activeTab}
                layoutType={activeTab === 'videos' ? 'video' : 'photo-text'}
                globalMuted={globalMuted}
                isGlobalImmersive={isImmersiveMode}
                onCommentsOpenChange={setIsCommentsOpen}
                onInteractionStart={handleInteractionStart}
                onInteractionEnd={handleInteractionEnd}
                onMarkAsViewed={markAsViewed}
                onGlobalMuteToggle={toggleGlobalMute}
                onImmersiveModeChange={setIsImmersiveMode}
                onRevealNav={handleRevealNav}
              />
            ))}
            
            {isLoadingMore && <InfiniteScrollSkeleton count={2} />}
          </SectionErrorBoundary>
        ) : isOffline && cachedPosts.length > 0 ? (
          <SectionErrorBoundary sectionName="Cached Posts" onRetry={() => {}}>
            {/* Same header clearance as the main list (see above) */}
            {!isImmersiveMode && <div className="h-16" />}
            {cachedPosts.map((post) => {
              const uniqueKey = (post as any)._cycleKey || post.id;
              return (
                <div key={uniqueKey} className="snap-start snap-always">
                  <ImmersivePostCard
                    post={post as any}
                    isPromoted={false}
                    onCommentsOpenChange={setIsCommentsOpen}
                    onInteractionStart={handleInteractionStart}
                    onInteractionEnd={handleInteractionEnd}
                    onView={() => {}}
                    allPosts={cachedPosts as any[]}
                    onMarkAsViewed={() => {}}
                    globalMuted={globalMuted}
                    onGlobalMuteToggle={toggleGlobalMute}
                    onImmersiveModeChange={setIsImmersiveMode}
                    onImmersiveTap={() => setShowNav(true)}
                    isGlobalImmersive={isImmersiveMode}
                  />
                </div>
              );
            })}
          </SectionErrorBoundary>
        ) : null}
        </div>
      </SwipeableTabs>

      {/* Bottom bar — mobile parity: Feed, Chats, "+" create, Wallet, Profile.
          It stays visible while scrolling in normal mode (pinned, like the
          mobile app) and over the immersive video in fullscreen; only
          comments or the creation sheet hide it. */}
      <BottomNav
        hidden={isCommentsOpen || postStep !== null}
        onCreateClick={handleCreatePost}
      />

      {/* Native Creation Sheet */}
      <NativeCreationSheet
        open={postStep === 'selector'}
        onClose={() => setPostStep(null)}
        onVideoSelect={() => setPostStep('video')}
        onPhotoPlusSelect={() => setPostStep('photoplus')}
        onStorySelect={() => setPostStep('story')}
        onLiveSelect={() => {
          setPostStep(null);
          navigate('/live');
        }}
      />

      {/* Native Camera for Video */}
      {postStep === 'video' && (
        <NativeCameraView
          onCapture={(media) => {
            setSelectedMedia([media]);
            setPostStep('videoGallery');
          }}
          onClose={() => setPostStep(null)}
          onGalleryOpen={() => setPostStep('videoGallery')}
        />
      )}

      {/* Native Gallery Picker for Video */}
      {postStep === 'videoGallery' && selectedMedia.length === 0 && (
        <NativeGalleryPicker
          open={true}
          onClose={() => setPostStep(null)}
          onSelect={(items) => {
            setSelectedMedia(items);
          }}
          onCameraOpen={() => setPostStep('video')}
          acceptType="video"
        />
      )}

      {/* Story Creation */}
      {postStep === 'story' && (
        <CreateStoryModal
          open={true}
          onClose={() => setPostStep(null)}
          onSuccess={() => {
            setPostStep(null);
            toast({
              title: 'Story created!',
              description: 'Your story has been shared.',
            });
          }}
        />
      )}

      {/* Photo+ Post Creator */}
      {postStep === 'photoplus' && (
        <PhotoPlusPostCreator
          open={true}
          onClose={() => setPostStep(null)}
          onSuccess={() => {
            refetch();
          }}
        />
      )}

      {/* Video Post Details */}
      {postStep === 'videoGallery' && selectedMedia.length > 0 && (
        <PostDetails
          media={selectedMedia}
          onSubmit={handlePostSubmit}
          onClose={() => {
            setPostStep(null);
            setSelectedMedia([]);
            setCurrentMediaIndex(0);
          }}
          onBack={() => {
            // Go back to gallery to reselect video
            setSelectedMedia([]);
          }}
        />
      )}

      {/* Fullscreen Live Content Viewer */}
      {showLiveViewer && liveContent && liveContent.length > 0 && (
        <FullscreenLiveViewer
          liveContent={liveContent.map(item => ({
            ...item,
            host: {
              id: (item.host as any)?.id,
              display_name: item.host?.display_name || 'Unknown Host',
              username: item.host?.username || 'unknown',
              avatar_url: item.host?.avatar_url || '',
            }
          }))}
          onClose={() => setShowLiveViewer(false)}
        />
      )}
    </div>
  );
};

export default Feed;
