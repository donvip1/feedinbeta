import { useState, useEffect, useCallback } from 'react';
import { useNavigate } from 'react-router-dom';
import { supabase } from '@/integrations/supabase/client';
import { lovable } from '@/integrations/lovable/index';
import { useToast } from '@/hooks/use-toast';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import { Label } from '@/components/ui/label';
import { Loader2, Eye, EyeOff, Check, X, AtSign, User, Mail, Lock, Gift } from 'lucide-react';
import { z } from 'zod';
import { getOrCreateFingerprint } from '@/lib/device-fingerprint';

// Strong password requirements
const passwordSchema = z.string()
  .min(8, 'Password must be at least 8 characters')
  .max(128, 'Password too long')
  .regex(/[A-Z]/, 'Password must contain at least one uppercase letter')
  .regex(/[a-z]/, 'Password must contain at least one lowercase letter')
  .regex(/[0-9]/, 'Password must contain at least one number')
  .regex(/[^A-Za-z0-9]/, 'Password must contain at least one special character');

const signupSchema = z.object({
  email: z.string().trim().email('Invalid email address').max(255, 'Email too long'),
  password: passwordSchema,
  displayName: z.string().trim().min(2, 'Display name must be at least 2 characters').max(50, 'Display name too long'),
  username: z.string().trim()
    .min(3, 'Username must be at least 3 characters')
    .max(30, 'Username too long')
    .regex(/^[a-z0-9_]+$/, 'Username can only contain lowercase letters, numbers, and underscores')
    .transform(val => val.toLowerCase()),
});

interface SignUpFormProps {
  onEmailAlreadyExists?: (email: string) => void;
  onSwitchToSignIn: () => void;
  referrerUsername?: string | null;
}

export const SignUpForm = ({ onEmailAlreadyExists, onSwitchToSignIn, referrerUsername }: SignUpFormProps) => {
  const navigate = useNavigate();
  const { toast } = useToast();
  const [loading, setLoading] = useState(false);
  const [googleLoading, setGoogleLoading] = useState(false);
  const [showPassword, setShowPassword] = useState(false);
  const [showConfirmPassword, setShowConfirmPassword] = useState(false);
  const [usernameAvailable, setUsernameAvailable] = useState<boolean | null>(null);
  const [checkingUsername, setCheckingUsername] = useState(false);
  const [fraudCheckLoading, setFraudCheckLoading] = useState(false);
  const [formData, setFormData] = useState({
    email: '',
    displayName: '',
    username: '',
    password: '',
    confirmPassword: '',
  });

  // Real-time validation states
  const [touched, setTouched] = useState({
    email: false,
    displayName: false,
    username: false,
    password: false,
    confirmPassword: false,
  });

  // Validation checks
  const emailValid = /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(formData.email);
  const displayNameValid = formData.displayName.length >= 2 && formData.displayName.length <= 50;
  const usernameValid = /^[a-z0-9_]{3,30}$/.test(formData.username.toLowerCase());
  const passwordsMatch = formData.password === formData.confirmPassword && formData.confirmPassword.length > 0;

  // Password strength indicators
  const passwordChecks = {
    length: formData.password.length >= 8,
    uppercase: /[A-Z]/.test(formData.password),
    lowercase: /[a-z]/.test(formData.password),
    number: /[0-9]/.test(formData.password),
    special: /[^A-Za-z0-9]/.test(formData.password),
  };

  const passwordStrength = Object.values(passwordChecks).filter(Boolean).length;
  const passwordValid = passwordStrength === 5;

  // Debounced username availability check
  const checkUsernameAvailability = useCallback(async (username: string) => {
    if (username.length < 3 || !/^[a-z0-9_]+$/.test(username)) {
      setUsernameAvailable(null);
      return;
    }

    setCheckingUsername(true);
    try {
      const { data, error } = await supabase
        .from('profiles')
        .select('id')
        .eq('username', username.toLowerCase())
        .maybeSingle();

      if (error) {
        console.warn('Username check error:', error.message);
        setUsernameAvailable(null);
      } else {
        setUsernameAvailable(!data);
      }
    } catch (err) {
      console.warn('Username check failed:', err);
      setUsernameAvailable(null);
    } finally {
      setCheckingUsername(false);
    }
  }, []);

  // Debounce username check
  useEffect(() => {
    if (!formData.username || formData.username.length < 3) {
      setUsernameAvailable(null);
      return;
    }

    const timer = setTimeout(() => {
      checkUsernameAvailability(formData.username);
    }, 500);

    return () => clearTimeout(timer);
  }, [formData.username, checkUsernameAvailability]);

  const handleGoogleSignUp = async () => {
    setGoogleLoading(true);
    try {
      const { error } = await lovable.auth.signInWithOAuth("google", {
        redirect_uri: window.location.origin,
      });

      if (error) throw error;
    } catch (error: any) {
      toast({
        title: "Google sign up failed",
        description: error.message || 'Could not sign up with Google',
        variant: "destructive",
      });
      setGoogleLoading(false);
    }
  };

  const handleSignUp = async () => {
    if (formData.password !== formData.confirmPassword) {
      toast({
        title: "Passwords don't match",
        description: "Please make sure both passwords are identical",
        variant: "destructive",
      });
      return;
    }

    if (usernameAvailable === false) {
      toast({
        title: "Username taken",
        description: "Please choose a different username",
        variant: "destructive",
      });
      return;
    }

    setLoading(true);
    setFraudCheckLoading(true);
    
    try {
      const redirectUrl = `${window.location.origin}/`;

      const validated = signupSchema.parse({
        email: formData.email,
        password: formData.password,
        displayName: formData.displayName,
        username: formData.username,
      });

      // Get device fingerprint for fraud detection
      const fingerprint = await getOrCreateFingerprint();
      
      // Check for fraud/duplicate accounts
      const { data: fraudCheck, error: fraudError } = await supabase.functions.invoke('fraud-detection', {
        body: {
          action: 'check_signup',
          email: validated.email,
          fingerprint,
        },
      });

      setFraudCheckLoading(false);

      if (fraudError) {
        console.warn('Fraud check failed:', fraudError);
        // Continue with signup even if fraud check fails
      } else if (fraudCheck && !fraudCheck.allowed) {
        toast({
          title: "Account creation blocked",
          description: fraudCheck.reasons?.join('. ') || 'Unable to create account at this time.',
          variant: "destructive",
        });
        setLoading(false);
        return;
      }

      // Get referrer ID if there's a referrer username
      let referrerId: string | null = null;
      const storedReferrer = sessionStorage.getItem('referrer_username') || referrerUsername;
      
      if (storedReferrer) {
        const { data: referrerData } = await supabase
          .from('profiles')
          .select('id')
          .eq('username', storedReferrer.toLowerCase())
          .maybeSingle();
        
        if (referrerData) {
          referrerId = referrerData.id;
        }
      }

      const { data, error } = await supabase.auth.signUp({
        email: validated.email,
        password: validated.password,
        options: {
          emailRedirectTo: redirectUrl,
          data: {
            display_name: validated.displayName,
            username: validated.username,
            referred_by: referrerId,
            signup_fingerprint: fingerprint,
          },
        },
      });

      if (error) {
        if (error.message.includes('already registered')) {
          if (onEmailAlreadyExists) {
            onEmailAlreadyExists(formData.email);
          }
          throw new Error('An account with this email already exists. Please sign in instead.');
        }
        throw error;
      }

      // If signup successful, increment referrer's count
      if (data.user && referrerId) {
        try {
          await supabase.rpc('increment_referral_count' as any, { referrer_id: referrerId });
        } catch (e) {
          console.warn('Failed to increment referral count:', e);
        }
        sessionStorage.removeItem('referrer_username');
      }

      if (data.user && !data.session) {
        toast({
          title: "Check your email",
          description: "We've sent you a confirmation link to complete signup",
        });
        return;
      }

      toast({
        title: "Account created!",
        description: referrerId ? "Welcome to feedin! Thanks for using a referral." : "Welcome to feedin",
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
          title: "Sign up failed",
          description: error.message || 'Unable to create account',
          variant: "destructive",
        });
      }
    } finally {
      setLoading(false);
      setFraudCheckLoading(false);
    }
  };

  const handleKeyDown = (e: React.KeyboardEvent) => {
    if (e.key === 'Enter' && !loading && canSubmit) {
      e.preventDefault();
      handleSignUp();
    }
  };

  // Allow submit if username is available (true) or still checking (null) - but not if explicitly unavailable (false)
  const canSubmit = emailValid && displayNameValid && usernameValid && passwordValid && passwordsMatch && usernameAvailable !== false && !checkingUsername;

  const ValidationIcon = ({ valid, show }: { valid: boolean; show: boolean }) => {
    if (!show) return null;
    return valid ? (
      <Check className="w-4 h-4 text-white" />
    ) : (
      <X className="w-4 h-4 text-[#FFE1E1]" />
    );
  };

  return (
    <form method="post" action="#" onSubmit={(e) => { e.preventDefault(); if (!loading && canSubmit) handleSignUp(); }} className="space-y-5">
      <div className="space-y-4">
        {/* Display Name Input */}
        <div className="space-y-1.5">
          <Label htmlFor="display-name" className="text-[13px] font-bold text-white">Display Name</Label>
          <div className="relative">
            <User className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="display-name"
              type="text"
              placeholder="John Doe"
              value={formData.displayName}
              onChange={(e) => setFormData({ ...formData, displayName: e.target.value })}
              onBlur={() => setTouched({ ...touched, displayName: true })}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="name"
              className="h-12 rounded-none border-0 border-b border-white/25 bg-transparent pl-9 pr-8 text-base text-white placeholder:text-white/60 focus-visible:ring-0 focus-visible:ring-offset-0"
            />
            <div className="absolute right-0 top-1/2 -translate-y-1/2">
              <ValidationIcon valid={displayNameValid} show={touched.displayName && formData.displayName.length > 0} />
            </div>
          </div>
        </div>

        {/* Username Input */}
        <div className="space-y-1.5">
          <Label htmlFor="signup-username" className="text-[13px] font-bold text-white">Username</Label>
          <div className="relative">
            <AtSign className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="signup-username"
              type="text"
              placeholder="johndoe"
              value={formData.username}
              onChange={(e) => setFormData({ ...formData, username: e.target.value.toLowerCase().replace(/[^a-z0-9_]/g, '') })}
              onBlur={() => setTouched({ ...touched, username: true })}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="username"
              className="h-12 rounded-none border-0 border-b border-white/25 bg-transparent pl-9 pr-8 text-base text-white placeholder:text-white/60 focus-visible:ring-0 focus-visible:ring-offset-0"
            />
            <div className="absolute right-0 top-1/2 -translate-y-1/2">
              {checkingUsername ? (
                <Loader2 className="w-4 h-4 animate-spin text-white/80" />
              ) : usernameAvailable === true ? (
                <Check className="w-4 h-4 text-white" />
              ) : usernameAvailable === false ? (
                <X className="w-4 h-4 text-[#FFE1E1]" />
              ) : touched.username && usernameValid ? (
                <Check className="w-4 h-4 text-white" />
              ) : touched.username && formData.username.length > 0 ? (
                <X className="w-4 h-4 text-[#FFE1E1]" />
              ) : null}
            </div>
          </div>
          {usernameAvailable === false && (
            <p className="text-xs font-semibold text-[#FFE1E1]">Username is taken</p>
          )}
        </div>

        {/* Email Input */}
        <div className="space-y-1.5">
          <Label htmlFor="signup-email" className="text-[13px] font-bold text-white">Email</Label>
          <div className="relative">
            <Mail className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="signup-email"
              type="email"
              placeholder="you@example.com"
              value={formData.email}
              onChange={(e) => setFormData({ ...formData, email: e.target.value })}
              onBlur={() => setTouched({ ...touched, email: true })}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="email"
              className="h-12 rounded-none border-0 border-b border-white/25 bg-transparent pl-9 pr-8 text-base text-white placeholder:text-white/60 focus-visible:ring-0 focus-visible:ring-offset-0"
            />
            <div className="absolute right-0 top-1/2 -translate-y-1/2">
              <ValidationIcon valid={emailValid} show={touched.email && formData.email.length > 0} />
            </div>
          </div>
        </div>

        {/* Password Input */}
        <div className="space-y-1.5">
          <Label htmlFor="signup-password" className="text-[13px] font-bold text-white">Password</Label>
          <div className="relative">
            <Lock className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="signup-password"
              type={showPassword ? 'text' : 'password'}
              placeholder="Create a strong password"
              value={formData.password}
              onChange={(e) => setFormData({ ...formData, password: e.target.value })}
              onBlur={() => setTouched({ ...touched, password: true })}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="new-password"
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

          {/* Password Strength Bar */}
          {formData.password && (
            <div className="space-y-2 animate-fade-in pt-1">
              <div className="flex gap-1">
                {[1, 2, 3, 4, 5].map((level) => (
                  <div
                    key={level}
                    className={`h-1.5 flex-1 rounded-full transition-all duration-300 ${
                      passwordStrength >= level ? 'bg-white' : 'bg-white/25'
                    }`}
                  />
                ))}
              </div>
              <div className="flex flex-wrap gap-x-3 gap-y-1 text-xs">
                {Object.entries(passwordChecks).map(([key, valid]) => (
                  <span
                    key={key}
                    className={`flex items-center gap-1 transition-colors ${valid ? 'text-white' : 'text-white/60'}`}
                  >
                    {valid ? <Check className="w-3 h-3" /> : <X className="w-3 h-3" />}
                    {key === 'length' ? '8+ chars' : key === 'uppercase' ? 'A-Z' : key === 'lowercase' ? 'a-z' : key === 'number' ? '0-9' : 'Symbol'}
                  </span>
                ))}
              </div>
            </div>
          )}
        </div>

        {/* Confirm Password Input */}
        <div className="space-y-1.5">
          <Label htmlFor="confirm-password" className="text-[13px] font-bold text-white">Confirm Password</Label>
          <div className="relative">
            <Lock className="absolute left-0 top-1/2 h-5 w-5 -translate-y-1/2 text-white/80" />
            <Input
              id="confirm-password"
              type={showConfirmPassword ? 'text' : 'password'}
              placeholder="Confirm your password"
              value={formData.confirmPassword}
              onChange={(e) => setFormData({ ...formData, confirmPassword: e.target.value })}
              onBlur={() => setTouched({ ...touched, confirmPassword: true })}
              onKeyDown={handleKeyDown}
              disabled={loading}
              autoComplete="new-password"
              className="h-12 rounded-none border-0 border-b border-white/25 bg-transparent pl-9 pr-10 text-base text-white placeholder:text-white/60 focus-visible:ring-0 focus-visible:ring-offset-0"
            />
            <button
              type="button"
              onClick={() => setShowConfirmPassword(!showConfirmPassword)}
              className="absolute right-0 top-1/2 -translate-y-1/2 text-white/80 hover:text-white transition-colors"
              tabIndex={-1}
            >
              {showConfirmPassword ? <EyeOff className="h-5 w-5" /> : <Eye className="h-5 w-5" />}
            </button>
          </div>
          {touched.confirmPassword && formData.confirmPassword && !passwordsMatch && (
            <p className="text-xs font-semibold text-[#FFE1E1] flex items-center gap-1">
              <X className="w-3 h-3" /> Passwords don&apos;t match
            </p>
          )}
          {passwordsMatch && formData.confirmPassword && (
            <p className="text-xs font-semibold text-white flex items-center gap-1">
              <Check className="w-3 h-3" /> Passwords match
            </p>
          )}
        </div>

        {/* Submit Button */}
        <Button
          type="submit"
          disabled={loading || !canSubmit}
          className="h-[52px] w-full rounded-full bg-white text-base font-extrabold text-[#FF3D9A] shadow-[0_10px_24px_rgba(0,0,0,0.2)] hover:bg-white/90 disabled:opacity-60"
        >
          {loading ? (
            <Loader2 className="h-[22px] w-[22px] animate-spin text-[#FF3D9A]" />
          ) : (
            'Create Account'
          )}
        </Button>
      </div>

      {/* Or divider */}
      <div className="flex items-center gap-3">
        <div className="h-px flex-1 bg-white/25" />
        <span className="text-xs font-semibold text-white/60">or</span>
        <div className="h-px flex-1 bg-white/25" />
      </div>

      {/* Google Sign Up Button */}
      <Button
        type="button"
        onClick={handleGoogleSignUp}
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

      {/* Switch to Sign In */}
      <p className="pt-1 text-center text-[15px] text-white/80">
        Already have an account?{' '}
        <button
          type="button"
          onClick={onSwitchToSignIn}
          className="text-[15px] font-extrabold text-white underline underline-offset-2 hover:text-white/80"
        >
          Sign In
        </button>
      </p>

      {/* Terms */}
      <p className="text-xs text-center text-white/70">
        By signing up, you agree to our{' '}
        <a href="/terms" className="text-white underline underline-offset-2 hover:text-white/80">Terms of Service</a>
        {' '}and{' '}
        <a href="/privacy" className="text-white underline underline-offset-2 hover:text-white/80">Privacy Policy</a>
      </p>
    </form>
  );
};
