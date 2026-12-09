import { useState, useEffect } from 'react';
import { useNavigate } from 'react-router-dom';
import { supabase } from '@/integrations/supabase/client';
import { lovable } from '@/integrations/lovable/index';
import { useToast } from '@/hooks/use-toast';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { User, Loader2, Eye, EyeOff, Lock } from 'lucide-react';
import { z } from 'zod';

const loginSchema = z.object({
  identifier: z.string().trim().min(3, 'Please enter your email or username'),
  password: z.string().min(6, 'Password must be at least 6 characters').max(128, 'Password too long'),
});

// Rate limiting state (in-memory for client-side)
const loginAttempts = new Map<string, { count: number; lastAttempt: number }>();
const MAX_ATTEMPTS = 5;
const LOCKOUT_DURATION = 15 * 60 * 1000; // 15 minutes

function checkRateLimit(identifier: string): { allowed: boolean; waitTime: number } {
  const now = Date.now();
  const attempts = loginAttempts.get(identifier);

  if (!attempts) {
    return { allowed: true, waitTime: 0 };
  }

  if (now - attempts.lastAttempt > LOCKOUT_DURATION) {
    loginAttempts.delete(identifier);
    return { allowed: true, waitTime: 0 };
  }

  if (attempts.count >= MAX_ATTEMPTS) {
    const waitTime = LOCKOUT_DURATION - (now - attempts.lastAttempt);
    return { allowed: false, waitTime };
  }

  return { allowed: true, waitTime: 0 };
}

function recordLoginAttempt(identifier: string, success: boolean): void {
  const now = Date.now();

  if (success) {
    loginAttempts.delete(identifier);
    return;
  }

  const attempts = loginAttempts.get(identifier);
  if (attempts) {
    loginAttempts.set(identifier, { count: attempts.count + 1, lastAttempt: now });
  } else {
    loginAttempts.set(identifier, { count: 1, lastAttempt: now });
  }
}

interface SignInFormProps {
  onForgotPassword: () => void;
  onSwitchToSignUp: () => void;
  prefillEmail?: string;
}

export const SignInForm = ({ onForgotPassword, onSwitchToSignUp, prefillEmail }: SignInFormProps) => {
  const navigate = useNavigate();
  const { toast } = useToast();
  const [loading, setLoading] = useState(false);
  const [googleLoading, setGoogleLoading] = useState(false);
  const [showPassword, setShowPassword] = useState(false);
  const [identifier, setIdentifier] = useState(prefillEmail || '');
  const [password, setPassword] = useState('');
  // The mobile design has no "Remember me" checkbox; the session stays
  // persistent by default, as it was when the box was checked.
  const [rememberMe] = useState(true);

  // Update identifier when prefillEmail changes
  useEffect(() => {
    if (prefillEmail) {
      setIdentifier(prefillEmail);
    }
  }, [prefillEmail]);

  const isEmail = (value: string) => {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
  };

  const handleSignIn = async () => {
    const { allowed, waitTime } = checkRateLimit(identifier);
    if (!allowed) {
      toast({
        title: "Too many attempts",
        description: `Please wait ${Math.ceil(waitTime / 60000)} minutes before trying again`,
        variant: "destructive",
      });
      return;
    }

    setLoading(true);
    try {
      const validated = loginSchema.parse({ identifier, password });
      let email = validated.identifier;

      // If not an email, look up the email by username
      if (!isEmail(validated.identifier)) {
        const { data: userEmail, error: lookupError } = await supabase
          .rpc('get_user_email_by_username', { p_username: validated.identifier });

        if (lookupError || !userEmail) {
          recordLoginAttempt(identifier, false);
          throw new Error('Invalid username or password');
        }
        email = userEmail;
      }

      const { error } = await supabase.auth.signInWithPassword({
        email,
        password: validated.password,
      });

      if (error) {
        recordLoginAttempt(identifier, false);
        throw new Error('Invalid credentials');
      }

      recordLoginAttempt(identifier, true);
      
      // Store last login method for convenience
      if (rememberMe) {
        localStorage.setItem('lastLoginMethod', isEmail(identifier) ? 'email' : 'username');
        localStorage.setItem('lastLoginIdentifier', identifier);
      }
      
      setPassword('');

      toast({
        title: "Welcome back!",
        description: "Successfully signed in",
      });
      navigate('/');
    } catch (error: any) {
      if (error instanceof z.ZodError) {
        toast({
          title: "Validation Error",
          description: error.errors[0].message,
          variant: "destructive",
        });
      } else {
        toast({
          title: "Sign in failed",
          description: error.message || 'Invalid credentials',
          variant: "destructive",
        });
      }
    } finally {
      setLoading(false);
    }
  };

  const handleGoogleSignIn = async () => {
    setGoogleLoading(true);
    try {
      const { error } = await lovable.auth.signInWithOAuth("google", {
        redirect_uri: window.location.origin,
      });

      if (error) {
        throw error;
      }
    } catch (error: any) {
      toast({
        title: "Google sign in failed",
        description: error.message || 'Could not sign in with Google',
        variant: "destructive",
      });
      setGoogleLoading(false);
    }
  };

  const handleKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === 'Enter' && !loading) {
      e.preventDefault();
      handleSignIn();
    }
  };

  return (
    <form method="post" action="#" onSubmit={(e) => { e.preventDefault(); if (!loading) handleSignIn(); }} className="space-y-5">
      {/* Email/Username Sign In */}
      <div className="space-y-4">
        <div className="space-y-1.5">
          <Label htmlFor="identifier" className="text-[13px] font-bold text-white">Email or username</Label>
          <div className="relative">
            <User className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="identifier"
              type="text"
              placeholder="Enter email or username"
              value={identifier}
              onChange={(e) => setIdentifier(e.target.value.trim())}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="username"
              className="h-12 rounded-none border-0 border-b border-white/25 bg-transparent pl-9 pr-2 text-base text-white placeholder:text-white/60 focus-visible:ring-0 focus-visible:ring-offset-0"
            />
          </div>
        </div>

        <div className="space-y-1.5">
          <Label htmlFor="password" className="text-[13px] font-bold text-white">Password</Label>
          <div className="relative">
            <Lock className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="password"
              type={showPassword ? 'text' : 'password'}
              placeholder="Enter your password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="current-password"
              className="h-12 rounded-none border-0 border-b border-white/25 bg-transparent pl-9 pr-10 text-base text-white placeholder:text-white/60 focus-visible:ring-0 focus-visible:ring-offset-0"
            />
            <button
              type="button"
              onClick={() => setShowPassword(!showPassword)}
              className="absolute right-0 top-1/2 -translate-y-1/2 text-white/80 hover:text-white transition-colors"
              tabIndex={-1}
            >
              {showPassword ? <EyeOff className="h-5 w-5" /> : <Eye className="h-5 w-5" />}
            </button>
          </div>
        </div>

        {/* Forgot Password */}
        <div className="flex justify-end -mt-1">
          <button
            type="button"
            onClick={onForgotPassword}
            className="text-[13.5px] font-bold text-white hover:text-white/80 transition-colors"
          >
            Forgot Password?
          </button>
        </div>

        <Button
          type="submit"
          disabled={loading || !identifier || !password}
          className="h-[52px] w-full rounded-full bg-white text-base font-extrabold text-[#FF3D9A] shadow-[0_10px_24px_rgba(0,0,0,0.2)] hover:bg-white/90 disabled:opacity-60"
        >
          {loading ? (
            <Loader2 className="h-[22px] w-[22px] animate-spin text-[#FF3D9A]" />
          ) : (
            'Sign In'
          )}
        </Button>
      </div>

      {/* Or divider */}
      <div className="flex items-center gap-3">
        <div className="h-px flex-1 bg-white/25" />
        <span className="text-xs font-semibold text-white/60">or</span>
        <div className="h-px flex-1 bg-white/25" />
      </div>

      {/* Google Sign In Button */}
      <Button
        type="button"
        onClick={handleGoogleSignIn}
        disabled={googleLoading || loading}
        className="h-[52px] w-full rounded-full border border-white/25 bg-white/10 text-[15px] font-bold text-white hover:bg-white/20 disabled:opacity-60"
      >
        {googleLoading ? (
          <Loader2 className="mr-2 h-5 w-5 animate-spin" />
        ) : (
          <span className="mr-3 flex h-[22px] w-[22px] items-center justify-center rounded-full bg-white text-[15px] font-extrabold leading-none text-[#4285F4]">
            G
          </span>
        )}
        Sign in with Google
      </Button>

      {/* Switch to Sign Up */}
      <p className="pt-1 text-center text-[15px] text-white/80">
        Don&apos;t have an account?{' '}
        <button
          type="button"
          onClick={onSwitchToSignUp}
          className="text-[15px] font-extrabold text-white underline underline-offset-2 hover:text-white/80"
        >
          Sign Up
        </button>
      </p>
    </form>
  );
};
